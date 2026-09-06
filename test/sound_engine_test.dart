import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/audio/audio_spec_reader.dart';
import 'package:music_sync/core/audio/equalizer.dart';
import 'package:music_sync/core/audio/output_route.dart';
import 'package:path/path.dart' as p;

/// The equaliser is designed in Dart and only *run* natively, so its maths can
/// be checked here — on a machine with no audio hardware at all — rather than
/// by ear on a phone. If these pass, both platforms are filtering correctly,
/// because both platforms are handed these exact coefficients.
void main() {
  group('band design', () {
    test('a band at unity is a pass-through', () {
      final biquad = designBand(
        frequency: 1000,
        gainDb: 0,
        sampleRate: 48000,
        type: BandType.peaking,
      );
      expect(biquad.isIdentity, isTrue);
    });

    test('a peaking band hits its stated gain at its centre frequency', () {
      final biquad = designBand(
        frequency: 1000,
        gainDb: 6,
        sampleRate: 48000,
        type: BandType.peaking,
      );
      final db = 20 * (biquad.magnitudeAt(1000, 48000)).logBase10();
      expect(db, closeTo(6, 0.01));
    });

    test('a peaking band leaves distant frequencies alone', () {
      final biquad = designBand(
        frequency: 1000,
        gainDb: 12,
        sampleRate: 48000,
        type: BandType.peaking,
      );
      final lowDb = 20 * (biquad.magnitudeAt(50, 48000)).logBase10();
      final highDb = 20 * (biquad.magnitudeAt(16000, 48000)).logBase10();
      expect(lowDb.abs(), lessThan(0.5));
      expect(highDb.abs(), lessThan(0.5));
    });

    test('a low shelf reaches full gain below its corner', () {
      final biquad = designBand(
        frequency: 100,
        gainDb: 6,
        sampleRate: 48000,
        type: BandType.lowShelf,
      );
      final deepDb = 20 * (biquad.magnitudeAt(20, 48000)).logBase10();
      final cornerDb = 20 * (biquad.magnitudeAt(100, 48000)).logBase10();
      final aboveDb = 20 * (biquad.magnitudeAt(4000, 48000)).logBase10();

      expect(deepDb, closeTo(6, 0.6));
      // A shelf passes through half its gain at the corner itself.
      expect(cornerDb, closeTo(3, 1));
      expect(aboveDb.abs(), lessThan(0.2));
    });

    test('a band above Nyquist is dropped rather than mis-designed', () {
      final biquad = designBand(
        frequency: 16000,
        gainDb: 6,
        // A 22.05 kHz file can't represent anything above 11 kHz.
        sampleRate: 22050,
        type: BandType.highShelf,
      );
      expect(biquad.isIdentity, isTrue);
    });

    test('coefficients stay finite across the whole usable range', () {
      for (final frequency in kEqFrequencies) {
        for (final gain in [-kEqMaxGainDb, -3.0, 3.0, kEqMaxGainDb]) {
          for (final rate in [44100.0, 48000.0, 96000.0, 192000.0]) {
            final biquad = designBand(
              frequency: frequency,
              gainDb: gain,
              sampleRate: rate,
              type: bandTypeAt(kEqFrequencies.indexOf(frequency)),
            );
            for (final value in biquad.toList()) {
              expect(
                value.isFinite,
                isTrue,
                reason: '$frequency Hz, $gain dB at $rate',
              );
            }
          }
        }
      }
    });
  });

  group('curves', () {
    test('a flat curve designs to nothing at all', () {
      final filters = EqCurve.flat.design(48000);
      expect(filters.every((f) => f.isIdentity), isTrue);
      expect(EqCurve.flat.isFlat, isTrue);
    });

    test('the drawn response matches the filters that will run', () {
      const curve = EqCurve(gainsDb: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0]);
      expect(curve.responseDbAt(1000), closeTo(6, 0.05));
      expect(curve.responseDbAt(100), closeTo(0, 0.5));
    });

    test('the response includes the preamp, so boosts look honest', () {
      const curve = EqCurve(gainsDb: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0]);
      final withHeadroom = curve.withAutoPreamp();
      expect(withHeadroom.preampDb, lessThan(0));
      expect(
        withHeadroom.responseDbAt(1000),
        closeTo(6 + withHeadroom.preampDb, 0.05),
      );
    });

    test('headroom covers the tallest band and grows with overlap', () {
      const single = EqCurve(gainsDb: [0, 0, 0, 0, 0, 6, 0, 0, 0, 0]);
      const several = EqCurve(gainsDb: [6, 6, 6, 0, 0, 0, 0, 0, 0, 0]);

      expect(single.suggestedPreampDb, lessThanOrEqualTo(-6));
      expect(several.suggestedPreampDb, lessThan(single.suggestedPreampDb));
      expect(several.suggestedPreampDb, greaterThanOrEqualTo(kEqMinPreampDb));
    });

    test('a cut needs no headroom', () {
      const curve = EqCurve(gainsDb: [-6, -3, 0, 0, 0, 0, 0, 0, 0, 0]);
      expect(curve.suggestedPreampDb, 0);
    });

    test('gains are clamped to the usable range', () {
      final curve = EqCurve.flat.withGain(3, 40);
      expect(curve.gainAt(3), kEqMaxGainDb);
    });

    test('a curve survives a round trip through storage', () {
      final curve = const EqCurve(
        gainsDb: [1, -2.5, 3, 0, 0, 4.25, 0, -1, 0, 2],
      ).withAutoPreamp();
      final restored = EqCurve.decode(curve.encode());
      expect(restored, curve);
    });

    test('malformed storage is rejected rather than half-applied', () {
      expect(EqCurve.decode(''), isNull);
      expect(EqCurve.decode('nonsense'), isNull);
      expect(EqCurve.decode('0:1,2,3'), isNull, reason: 'too few bands');
      expect(EqCurve.decode('0:a,b,c,d,e,f,g,h,i,j'), isNull);
    });

    test('every shipped preset carries the headroom it needs', () {
      for (final preset in kEqPresets) {
        expect(preset.curve.gainsDb.length, kEqBandCount, reason: preset.id);
        expect(
          preset.curve.preampDb,
          closeTo(preset.curve.suggestedPreampDb, 0.01),
          reason: '${preset.id} would clip on boosted material',
        );
        // Nothing shipped should be able to drive a peak above unity.
        final peak = preset.curve.responseDbAt(60);
        expect(peak, lessThan(6.5), reason: preset.id);
      }
    });

    test('a preset is recognised again after being selected', () {
      final signature = presetById('signature');
      expect(presetMatching(signature.curve)?.id, 'signature');
      expect(presetMatching(signature.curve.withGain(0, 9)), isNull);
    });
  });

  group('output routes', () {
    test('AirPods are told apart from other Bluetooth headphones', () {
      expect(
        classifyOutput(typeHint: 'bluetoothA2dp', name: 'AirPods Pro'),
        OutputKind.airPods,
      );
      expect(
        classifyOutput(typeHint: 'bluetoothA2dp', name: 'WH-1000XM5'),
        OutputKind.bluetooth,
      );
    });

    test('wired and USB paths are recognised as the clean ones', () {
      expect(
        classifyOutput(typeHint: 'wiredHeadphones', name: 'Headphones'),
        OutputKind.wired,
      );
      expect(
        classifyOutput(typeHint: 'usbAudio', name: 'FiiO K7'),
        OutputKind.usbDac,
      );
      expect(OutputKind.wired.canBeBitPerfect, isTrue);
      expect(OutputKind.usbDac.canBeBitPerfect, isTrue);
      expect(OutputKind.airPods.canBeBitPerfect, isFalse);
    });

    test('a car system beats the plain Bluetooth classification', () {
      for (final name in [
        'CAR MULTIMEDIA',
        'Ford SYNC',
        'BMW 12345',
        'Audi MMI',
      ]) {
        expect(
          classifyOutput(typeHint: 'bluetoothA2dp', name: name),
          OutputKind.car,
          reason: name,
        );
      }
    });

    test('a brand name buried inside another word is not a car', () {
      // The first real run on Windows reported "Speakers (High Definition
      // Audio Device)" as a car, because "audi" hides inside "Audio".
      expect(
        classifyOutput(
          typeHint: 'builtInSpeaker',
          name: 'Speakers (High Definition Audio Device)',
        ),
        OutputKind.speaker,
      );
      expect(
        classifyOutput(typeHint: 'wiredHeadphones', name: 'USB Audio CODEC'),
        OutputKind.wired,
      );
    });

    test('a conclusive port type is never overridden by the device name', () {
      // Whatever a manufacturer calls it, a wire is a wire.
      expect(
        classifyOutput(typeHint: 'wiredHeadphones', name: 'Honda Civic'),
        OutputKind.wired,
      );
    });

    test('the tokens CoreAudio transports are reported as all classify', () {
      // macOS has no AVAudioSession and no port names to read: the plugin
      // reads `kAudioDevicePropertyTransportType` and spells the answer in
      // this vocabulary, so these are the exact strings the Mac sends. Every
      // one of them has to land somewhere other than `unknown`, or the Mac
      // silently gets a flat chain and no crossfeed offer.
      const macTransports = <String, OutputKind>{
        'builtInSpeaker': OutputKind.speaker,
        'wiredHeadphones': OutputKind.wired,
        'bluetooth': OutputKind.bluetooth,
        'usbAudio': OutputKind.usbDac,
        'hdmi': OutputKind.wired,
        'displayPort': OutputKind.wired,
        'thunderbolt': OutputKind.wired,
        'fireWire': OutputKind.wired,
        'airPlay': OutputKind.wireless,
      };
      macTransports.forEach((type, expected) {
        expect(
          classifyOutput(typeHint: type, name: 'Some Device'),
          expected,
          reason: type,
        );
      });
    });

    test('a macOS built-in device is told apart by its data source', () {
      // One CoreAudio device, one name, two very different outputs: the
      // transport type says only "built in", and `kAudioDevicePropertyDataSource`
      // is what separates the laptop's own drivers from the headphone jack.
      expect(
        classifyOutput(
          typeHint: 'builtInSpeaker',
          name: 'MacBook Air Speakers',
        ),
        OutputKind.speaker,
      );
      expect(
        classifyOutput(
          typeHint: 'wiredHeadphones',
          name: 'MacBook Air Speakers',
        ),
        OutputKind.wired,
      );
    });

    test('an aggregate or loopback device is not claimed as a real link', () {
      // BlackHole, Loopback, a multi-output device: something is between the
      // app and the hardware, so there is no honest claim to make about what
      // the link does to the music. Guessing `wired` here would promise
      // bit-perfect output through a virtual device that may be resampling.
      final kind = classifyOutput(typeHint: 'virtual', name: 'BlackHole 2ch');
      expect(kind, OutputKind.unknown);
      expect(kind.canBeBitPerfect, isFalse);
    });

    test('every wireless link is marked lossy, including AirPods', () {
      expect(OutputKind.airPods.isLossyLink, isTrue);
      expect(OutputKind.bluetooth.isLossyLink, isTrue);
      expect(OutputKind.wireless.isLossyLink, isTrue);
      expect(OutputKind.wired.isLossyLink, isFalse);
    });

    test('default curves stay within their own headroom', () {
      for (final kind in OutputKind.values) {
        final curve = defaultCurveFor(kind);
        expect(curve.gainsDb.length, kEqBandCount, reason: kind.name);
        expect(
          curve.preampDb,
          closeTo(curve.suggestedPreampDb, 0.01),
          reason: kind.name,
        );
      }
    });

    test('a wired path leaves a good headphone alone', () {
      expect(defaultCurveFor(OutputKind.wired).isFlat, isTrue);
      expect(defaultCurveFor(OutputKind.usbDac).isFlat, isTrue);
    });

    test('a phone speaker is cut, never boosted, at the bottom', () {
      final curve = defaultCurveFor(OutputKind.speaker);
      expect(curve.gainAt(0), lessThan(0));
      expect(curve.gainAt(1), lessThan(0));
    });
  });

  group('signal path', () {
    const lossless = AudioSpec(
      codec: AudioCodec.flac,
      sampleRate: 44100,
      bitDepth: 16,
    );
    const lossy = AudioSpec(codec: AudioCodec.mp3, bitrate: 320000);

    test('a lossless file down a wire loses nothing', () {
      const path = SignalPath(spec: lossless, output: OutputKind.wired);
      expect(path.generations, 0);
      expect(path.isTransparent, isTrue);
    });

    test('lossless over Bluetooth costs one stage, streaming costs two', () {
      const path = SignalPath(spec: lossless, output: OutputKind.airPods);
      expect(path.generations, 1);
      expect(path.streamingGenerations, 2);
    });

    test('a lossy file over Bluetooth costs the same two as streaming', () {
      const path = SignalPath(spec: lossy, output: OutputKind.bluetooth);
      expect(path.generations, 2);
      expect(path.streamingGenerations, 2);
    });
  });

  group('quality tiers', () {
    test('bit depth and rate decide hi-res, not the extension', () {
      const cd = AudioSpec(
        codec: AudioCodec.flac,
        sampleRate: 44100,
        bitDepth: 16,
      );
      const hiRes = AudioSpec(
        codec: AudioCodec.flac,
        sampleRate: 96000,
        bitDepth: 24,
      );
      expect(cd.tier, QualityTier.lossless);
      expect(hiRes.tier, QualityTier.hiRes);
      expect(hiRes.badge, 'FLAC 24/96');
    });

    test('a lossy file never reports a bit depth', () {
      const spec = AudioSpec(codec: AudioCodec.mp3, bitrate: 320000);
      expect(spec.bitDepth, isNull);
      expect(spec.tier, QualityTier.highLossy);
      expect(spec.badge, 'MP3 320');
    });

    test('an unknown extension promises nothing', () {
      expect(
        AudioCodec.fromExtension('m4a').isLossless,
        isFalse,
        reason: 'm4a could be either codec; never assume the good one',
      );
      expect(const AudioSpec().tier, QualityTier.unknown);
    });
  });

  group('reading real files', () {
    final folder = Directory(p.join(Directory.current.path, '.testmusic'));
    final skip = folder.existsSync()
        ? null
        : 'Generated audio fixtures are absent. Run tool/make_test_music.ps1.';

    test('FLAC reports its true depth and rate', () {
      final file = _find(folder, '.flac');
      final spec = readAudioSpec(file, duration: const Duration(seconds: 2));
      expect(spec.codec, AudioCodec.flac);
      expect(spec.sampleRate, isNotNull);
      expect(spec.bitDepth, isNotNull);
      expect(spec.tier.isLossless, isTrue);
      expect(spec.bitrate, isNotNull, reason: 'derived from size and duration');
    }, skip: skip);

    test('WAV reports its true depth and rate', () {
      final file = _find(folder, '.wav');
      final spec = readAudioSpec(file);
      expect(spec.codec, AudioCodec.pcm);
      expect(spec.sampleRate, isNotNull);
      expect(spec.bitDepth, anyOf(8, 16, 24, 32));
      expect(spec.channels, isNotNull);
    }, skip: skip);

    test('an m4a is identified by its codec box, not its extension', () {
      final file = _find(folder, '.m4a');
      final spec = readAudioSpec(file);
      expect(spec.codec, anyOf(AudioCodec.aac, AudioCodec.alac));
      expect(spec.sampleRate, isNotNull);
    }, skip: skip);

    test('an MP3 keeps the values the tag reader supplied', () {
      final file = _find(folder, '.mp3');
      final spec = readAudioSpec(
        file,
        taggedSampleRate: 44100,
        taggedBitrate: 192000,
      );
      expect(spec.codec, AudioCodec.mp3);
      expect(spec.sampleRate, 44100);
      expect(spec.bitrate, 192000);
      expect(spec.bitDepth, isNull);
    }, skip: skip);

    test('a file that is not audio at all is survived', () {
      final file = File(p.join(Directory.current.path, 'pubspec.yaml'));
      final spec = readAudioSpec(file);
      expect(spec.codec, AudioCodec.unknown);
    });
  });
}

/// The first fixture with the given extension, at any depth.
File _find(Directory folder, String extension) {
  for (final entity in folder.listSync(recursive: true)) {
    if (entity is File && p.extension(entity.path).toLowerCase() == extension) {
      return entity;
    }
  }
  throw StateError('no $extension fixture in ${folder.path}');
}

extension on double {
  /// Base-10 logarithm, for turning a linear magnitude into decibels.
  double logBase10() {
    if (this <= 0) return double.negativeInfinity;
    return math.log(this) / math.ln10;
  }
}
