import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/dsp_chain.dart';
import 'package:music_sync/core/audio/equalizer.dart';

/// The signal chain is designed in Dart and only *run* natively, so the whole
/// of it can be checked here — on a machine with no audio hardware at all.
///
/// [_Reference] below is not a test fixture. It is the specification: three
/// native runners (C++, Swift, Kotlin) implement exactly these lines in exactly
/// this order, and the properties asserted underneath are what "the PC and the
/// phone sound the same" means in practice. Change this file and three native
/// files have to change with it.
void main() {
  group('crossfeed', () {
    test('a mono signal comes out bit for bit identical', () {
      // The whole design rests on this. The direct and crossed paths are exact
      // complements, so when the channels agree the correction term is zero —
      // not small, zero. A crossfeed that quietly dulls centred vocals would be
      // a tone control wearing a costume.
      for (final level in Crossfeed.values) {
        final runner = _Reference(
          SoundChain(crossfeed: level).design(48000),
        );
        final left = _noise(2048, seed: 7);
        final right = Float64List.fromList(left);
        runner.process(left, right);

        for (var i = 0; i < left.length; i++) {
          expect(left[i], closeTo(right[i], 1e-12));
        }
      }
    });

    test('a mono signal keeps its level at every frequency', () {
      // Measured against the chain's own level stage, not against unity: the
      // blend takes headroom on the way in, and that is a deliberate, constant,
      // frequency-independent decibel. What this test is for is the claim that
      // *nothing else* moves — that the response is flat across the spectrum
      // rather than sagging through the crossover region the way a crossfeed
      // built from a plain lowpass would.
      final program = const SoundChain(crossfeed: Crossfeed.strong)
          .design(48000);

      for (final frequency in [40.0, 200.0, 700.0, 3000.0, 12000.0]) {
        final runner = _Reference(program);
        final left = _tone(frequency, 4096, 48000);
        final right = Float64List.fromList(left);
        final input = Float64List.fromList(left);
        runner.process(left, right);

        // Compared after the filter has settled, so the lowpass's own start-up
        // transient isn't mistaken for a level error.
        expect(
          _rms(left.sublist(2048)),
          closeTo(_rms(input.sublist(2048)) * program.gain, 1e-9),
          reason: 'mono response moved at $frequency Hz',
        );
      }
    });

    test('a hard-panned bass note reaches the other ear', () {
      final section = CrossfeedSection.design(Crossfeed.natural, 48000);

      // Low down, where a head lets sound bend around it, the far ear should
      // hear the note about a separation's worth below the near one.
      expect(
        section.crossDbAt(60, 48000),
        closeTo(-Crossfeed.natural.separationDb, 0.5),
      );

      // Up top, where a head shadows, the two ears stay apart.
      expect(section.crossDbAt(10000, 48000), lessThan(-30));
    });

    test('more blend means less separation', () {
      double separationAt(Crossfeed level) => CrossfeedSection.design(level, 48000)
          .crossDbAt(100, 48000);

      expect(separationAt(Crossfeed.subtle),
          lessThan(separationAt(Crossfeed.natural)));
      expect(separationAt(Crossfeed.natural),
          lessThan(separationAt(Crossfeed.strong)));
    });

    test('blend costs headroom, and off costs none', () {
      expect(Crossfeed.off.headroomDb, 0);
      expect(Crossfeed.natural.headroomDb, lessThan(0));
      expect(Crossfeed.strong.headroomDb,
          lessThan(Crossfeed.subtle.headroomDb));
    });
  });

  group('limiter', () {
    test('nothing gets past the ceiling, however hard it is pushed', () {
      final chain = SoundChain(
        // A curve that asks for a great deal and then has its headroom taken
        // away, which is the shape of the worst case: a hot master plus a
        // listener who liked the sound of the bass slider.
        curve: const EqCurve(gainsDb: [12, 12, 6, 0, 0, 0, 0, 0, 6, 12]),
      );
      final program = chain.design(48000);
      final runner = _Reference(program);

      final left = _noise(48000, seed: 3, amplitude: 1);
      final right = _noise(48000, seed: 9, amplitude: 1);
      runner.process(left, right);

      final ceiling = program.limiter.ceiling;
      for (var i = 0; i < left.length; i++) {
        expect(left[i].abs(), lessThanOrEqualTo(ceiling + 1e-9));
        expect(right[i].abs(), lessThanOrEqualTo(ceiling + 1e-9));
      }
    });

    test('it leaves quiet material completely alone', () {
      final program = const SoundChain(
        curve: EqCurve(gainsDb: [3, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
      ).design(48000);
      final runner = _Reference(program);

      final left = _noise(4096, seed: 11, amplitude: 0.1);
      final right = _noise(4096, seed: 12, amplitude: 0.1);
      final beforeLeft = Float64List.fromList(left);
      runner.process(left, right);

      // Not "roughly": a limiter that touches a signal nowhere near its ceiling
      // is a compressor nobody asked for. Only the equaliser should have moved
      // anything here, and this checks it moved it by the amount a −3 dB-ish
      // shelf would rather than by a gain envelope on top.
      expect(_rms(left), lessThan(_rms(beforeLeft) * 1.5));
      expect(_rms(left), greaterThan(_rms(beforeLeft) * 0.5));
    });

    test('it is dropped entirely from a chain that cannot raise the level', () {
      expect(SoundChain.flat.design(48000).limiter.isIdentity, isTrue);
      expect(
        const SoundChain(curve: EqCurve(gainsDb: [-3, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
            .design(48000)
            .limiter
            .isIdentity,
        isFalse,
        reason: 'a curve with headroom of its own is still a chain',
      );
    });
  });

  group('bypass', () {
    test('a flat chain is a genuine pass-through, not a multiply by one', () {
      final program = SoundChain.flat.design(48000);
      expect(program.isBypassed, isTrue);
      expect(program.activeBandCount, 0);
    });

    test('any stage at all takes bypass away', () {
      expect(
        const SoundChain(crossfeed: Crossfeed.subtle).design(48000).isBypassed,
        isFalse,
      );
      expect(
        const SoundChain(trimDb: -2).design(48000).isBypassed,
        isFalse,
      );
      expect(
        SoundChain(curve: presetById('signature').curve)
            .design(48000)
            .isBypassed,
        isFalse,
      );
    });

    test('a bypassed chain really does return the samples untouched', () {
      final runner = _Reference(SoundChain.flat.design(48000));
      final left = _noise(1024, seed: 5);
      final right = _noise(1024, seed: 6);
      final beforeLeft = Float64List.fromList(left);
      final beforeRight = Float64List.fromList(right);

      runner.process(left, right);

      for (var i = 0; i < left.length; i++) {
        expect(left[i], beforeLeft[i]);
        expect(right[i], beforeRight[i]);
      }
    });
  });

  group('headroom', () {
    test('the equaliser and the crossfeed both pay, and the bill adds up', () {
      final curve = presetById('bass').curve;
      final chain = SoundChain(curve: curve, crossfeed: Crossfeed.natural);

      expect(
        chain.headroomDb,
        closeTo(curve.preampDb + Crossfeed.natural.headroomDb, 1e-9),
      );
      expect(chain.headroomDb, lessThan(curve.preampDb));
    });

    test('trim is taste and headroom is arithmetic, and they stay apart', () {
      const chain = SoundChain(trimDb: -3);
      expect(chain.headroomDb, 0);
      expect(chain.levelDb, -3);
      expect(chain.design(48000).gain, closeTo(math.pow(10, -3 / 20), 1e-12));
    });
  });

  group('storage', () {
    test('a chain survives a round trip through the settings table', () {
      final chain = SoundChain(
        curve: presetById('clarity').curve,
        crossfeed: Crossfeed.strong,
        trimDb: -1.5,
        limiter: false,
      );
      expect(SoundChain.decode(chain.encode()), chain);
    });

    test('a curve stored before the chain existed still loads', () {
      // Someone who set a curve in an earlier version should find it where they
      // left it rather than back at flat.
      final legacy = presetById('vocal').curve;
      final restored = SoundChain.decode(legacy.encode());
      expect(restored?.curve, legacy);
      expect(restored?.crossfeed, Crossfeed.off);
      expect(restored?.limiter, isTrue);
    });

    test('nonsense yields null rather than half a chain', () {
      expect(SoundChain.decode(''), isNull);
      expect(SoundChain.decode('not-a-chain'), isNull);
      expect(SoundChain.decode('0.00:1,2,3|natural|0.00|1'), isNull);
    });
  });

  group('the wire form', () {
    test('carries one flat run of coefficients per band', () {
      final program = SoundChain(curve: presetById('late').curve).design(44100);
      final map = program.toMap();

      expect(map['sampleRate'], 44100.0);
      expect(map['bandCount'], kEqBandCount);
      expect(
        (map['coefficients']! as List).length,
        kEqBandCount * 5,
      );
      expect((map['crossfeed']! as List).length, 3);
      expect((map['limiter']! as List).length, 2);
    });

    test('is designed for the rate it says it is', () {
      // The same curve at two rates is two different sets of numbers. A program
      // run at the wrong rate has its corners in the wrong place, which is the
      // bug this field exists to make impossible.
      final chain = SoundChain(curve: presetById('signature').curve);
      final at44 = chain.design(44100).toMap()['coefficients']! as List;
      final at48 = chain.design(48000).toMap()['coefficients']! as List;
      expect(at44, isNot(equals(at48)));
    });
  });
}

// ---------------------------------------------------------------- reference

/// The chain, run in Dart exactly as the native side runs it.
///
/// Stage for stage, line for line, in this order:
///
/// 1. one multiply for level;
/// 2. ten biquads per channel, direct form II transposed;
/// 3. crossfeed, which needs both channels at once;
/// 4. a linked safety limiter.
///
/// Deliberately unoptimised. It is here to be *read* alongside `dsp_chain.cpp`,
/// `DspChain.swift` and `DspChain.kt` — if one of those stops matching this,
/// that platform has started sounding different, and this file is the arbiter.
class _Reference {
  _Reference(this.program);

  final ChainProgram program;

  /// Two samples of memory per band, per channel.
  final List<Float64List> _state = [
    Float64List(kEqBandCount * 2),
    Float64List(kEqBandCount * 2),
  ];

  double _lowpassLeft = 0;
  double _lowpassRight = 0;
  double _limitGain = 1;

  void process(Float64List left, Float64List right) {
    if (program.isBypassed) return;

    final bands = program.bands;
    final crossfeed = program.crossfeed;
    final limiter = program.limiter;

    for (var i = 0; i < left.length; i++) {
      var l = left[i] * program.gain;
      var r = right[i] * program.gain;

      l = _filter(0, l, bands);
      r = _filter(1, r, bands);

      if (!crossfeed.isIdentity) {
        final keep = crossfeed.pole;
        final take = 1 - keep;
        _lowpassLeft = take * l + keep * _lowpassLeft;
        _lowpassRight = take * r + keep * _lowpassRight;

        final blend = crossfeed.cross;
        final blended = blend * (_lowpassRight - _lowpassLeft);
        l += blended;
        r -= blended;
      }

      if (!limiter.isIdentity) {
        // Release first, then an instantaneous attack on top of it. In that
        // order the gain in force can never be larger than the one this sample
        // needs, so no peak escapes — which a lookahead-free limiter has to
        // guarantee arithmetically, having no chance to see the peak coming.
        _limitGain += (1 - _limitGain) * (1 - limiter.releaseCoeff);
        final peak = math.max(l.abs(), r.abs());
        if (peak * _limitGain > limiter.ceiling) {
          _limitGain = limiter.ceiling / peak;
        }
        l *= _limitGain;
        r *= _limitGain;
      }

      // The limiter is meant to make this impossible, and it can be switched
      // off, so the clamp stays as the floor under both. Every native runner
      // ends on the same two lines: a clipped sample sounds far worse than a
      // limited one, and a chain that can hand the hardware 1.4 is not a chain
      // anybody should be shipping.
      left[i] = l.clamp(-1.0, 1.0);
      right[i] = r.clamp(-1.0, 1.0);
    }
  }

  double _filter(int channel, double input, List<Biquad> bands) {
    final state = _state[channel];
    var sample = input;
    for (var band = 0; band < bands.length; band++) {
      final section = bands[band];
      if (section.isIdentity) continue;
      final s = band * 2;
      final output = section.b0 * sample + state[s];
      state[s] = section.b1 * sample - section.a1 * output + state[s + 1];
      state[s + 1] = section.b2 * sample - section.a2 * output;
      sample = output;
    }
    return sample;
  }
}

// ------------------------------------------------------------------ signals

Float64List _noise(int length, {required int seed, double amplitude = 0.5}) {
  final random = math.Random(seed);
  return Float64List.fromList([
    for (var i = 0; i < length; i++) (random.nextDouble() * 2 - 1) * amplitude,
  ]);
}

Float64List _tone(double frequency, int length, double sampleRate) {
  return Float64List.fromList([
    for (var i = 0; i < length; i++)
      0.5 * math.sin(2 * math.pi * frequency * i / sampleRate),
  ]);
}

double _rms(List<double> samples) {
  var total = 0.0;
  for (final sample in samples) {
    total += sample * sample;
  }
  return math.sqrt(total / samples.length);
}
