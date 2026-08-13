/// The one seam between the Dart brain and each operating system's audio.
///
/// Everything above this file is universal: the filters are designed, the
/// headroom is worked out and the profile is chosen in Dart, identically on
/// every platform. Everything below it is the smallest native shim that will
/// run those numbers — an audio tap on iOS, an audio graph on Windows.
///
/// The contract is deliberately narrow. Native code receives coefficients and
/// applies them; it never decides how the app should sound. That's what keeps
/// the iPhone and the PC from drifting apart, and what lets the maths be tested
/// on a machine with no audio hardware at all.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'equalizer.dart';
import 'output_route.dart';

/// What the native side reported about itself.
class SoundEngineInfo {
  const SoundEngineInfo({
    required this.available,
    this.name = 'None',
    this.maxBands = 0,
    this.hardwareSampleRate,
  });

  /// No native effect on this platform or this build.
  static const SoundEngineInfo none = SoundEngineInfo(available: false);

  /// True when a real DSP is in the signal path.
  ///
  /// When this is false the app says so instead of showing sliders that move
  /// nothing — a fake equaliser is worse than no equaliser.
  final bool available;

  /// What's doing the work, shown in settings so the claim is checkable.
  final String name;

  /// How many biquad sections the native side will run.
  final int maxBands;

  /// The rate the output hardware is currently running at, when known.
  final double? hardwareSampleRate;

  SoundEngineInfo copyWith({double? hardwareSampleRate}) => SoundEngineInfo(
        available: available,
        name: name,
        maxBands: maxBands,
        hardwareSampleRate: hardwareSampleRate ?? this.hardwareSampleRate,
      );

  static SoundEngineInfo fromMap(Map<Object?, Object?>? map) {
    if (map == null) return SoundEngineInfo.none;
    return SoundEngineInfo(
      available: map['available'] == true,
      name: (map['engine'] as String?) ?? 'Native',
      maxBands: (map['maxBands'] as int?) ?? kEqBandCount,
      hardwareSampleRate: (map['sampleRate'] as num?)?.toDouble(),
    );
  }

  @override
  String toString() => 'SoundEngineInfo($name, available: $available)';
}

/// Talks to whatever native effect this platform provides.
class SoundBridge {
  const SoundBridge();

  static const MethodChannel _channel =
      MethodChannel('dev.seanmusic.music_sync/sound');

  static const EventChannel _routeChannel =
      EventChannel('dev.seanmusic.music_sync/sound_route');

  /// Asks the platform what it can do.
  ///
  /// A platform with no implementation answers with a missing-plugin error,
  /// which is not a failure — it's the honest answer that there is no DSP here.
  Future<SoundEngineInfo> probe() async {
    return _guard(
      () async => SoundEngineInfo.fromMap(
        await _channel.invokeMapMethod<Object?, Object?>('probe'),
      ),
      fallback: SoundEngineInfo.none,
    );
  }

  /// Turns the effect on or off without discarding its settings.
  Future<void> setEnabled(bool enabled) => _guard(
        () => _channel.invokeMethod<void>('setEnabled', {'enabled': enabled}),
        fallback: null,
      );

  /// Sends a designed curve down to the native side.
  ///
  /// Both forms of the same filter go over the wire. Coefficients are what a
  /// tap or a custom effect actually runs; the parametric description is for
  /// platforms whose built-in equaliser wants frequencies and gains instead.
  /// Designing once, here, means those two paths cannot disagree.
  Future<void> applyCurve(EqCurve curve, {required double sampleRate}) {
    final filters = curve.design(sampleRate);
    return _guard(
      () => _channel.invokeMethod<void>('setCurve', {
        'sampleRate': sampleRate,
        'preampDb': curve.preampDb,
        'coefficients': [for (final f in filters) f.toList()],
        'bands': [
          for (var i = 0; i < curve.gainsDb.length; i++)
            {
              'frequency': kEqFrequencies[i],
              'gainDb': curve.gainsDb[i],
              'type': bandTypeAt(i).name,
              'q': kEqPeakingQ,
            },
        ],
      }),
      fallback: null,
    );
  }

  /// Asks the hardware to run at [hertz], and reports what it actually chose.
  ///
  /// This is the cheapest real quality win available: a 44.1 kHz recording
  /// played on hardware locked to 48 kHz is resampled on the fly, every time.
  /// Asking the output to match the file removes that conversion. The device
  /// is free to refuse — Bluetooth usually does — so the returned rate is the
  /// truth and the requested one is only a wish.
  Future<double?> matchSampleRate(int hertz) => _guard(
        () async {
          final result = await _channel.invokeMethod<Object?>(
            'matchSampleRate',
            {'sampleRate': hertz},
          );
          return (result as num?)?.toDouble();
        },
        fallback: null,
      );

  /// Tells Android which audio session to hang the equaliser off.
  ///
  /// The one thing that is not the same on every platform. iOS finds the audio
  /// by watching for `AVPlayerItem`s and Windows owns the graph outright, but
  /// on Android the decoded audio belongs to just_audio's ExoPlayer, and the
  /// only handle on it is the session id that player reports. Nothing native
  /// can see across two plugins; Dart can, so Dart carries it over.
  ///
  /// iOS and Windows answer "not implemented", which arrives here as a missing
  /// plugin and is discarded — the same shape as every other call they don't
  /// have. Returns true when an effect is attached and running.
  Future<bool> attachSession(int? sessionId) => _guard(
        () async =>
            await _channel.invokeMethod<bool>(
              'attachSession',
              {'sessionId': sessionId ?? 0},
            ) ??
            false,
        fallback: false,
      );

  /// The current output, for platforms that report it natively.
  ///
  /// iOS is served by `audio_session` in Dart instead; this exists for Windows
  /// and Android, where the native side also knows the sample rate — which
  /// `audio_session` does not, and which the filters have to be designed for.
  Future<OutputRoute?> currentRoute() => _guard(
        () async => _routeFrom(
          await _channel.invokeMapMethod<Object?, Object?>('currentRoute'),
        ),
        fallback: null,
      );

  /// Route changes pushed by the platform.
  Stream<OutputRoute> routeChanges() => _routeChannel
      .receiveBroadcastStream()
      .map((event) => _routeFrom(event as Map<Object?, Object?>?))
      .where((route) => route != null)
      .cast<OutputRoute>()
      .handleError((Object error) {
    // A platform with no route stream simply never emits.
    debugPrint('Sound: route stream unavailable ($error)');
  });

  OutputRoute? _routeFrom(Map<Object?, Object?>? map) {
    if (map == null) return null;
    final name = (map['name'] as String?) ?? 'Output';
    return OutputRoute(
      kind: classifyOutput(
        typeHint: (map['type'] as String?) ?? '',
        name: name,
      ),
      name: name,
      sampleRate: (map['sampleRate'] as num?)?.round(),
    );
  }

  /// Runs a channel call, treating "this platform has no implementation" as an
  /// answer rather than an error.
  Future<T> _guard<T>(Future<T> Function() call, {required T fallback}) async {
    try {
      return await call();
    } on MissingPluginException {
      return fallback;
    } on PlatformException catch (error) {
      debugPrint('Sound: native call failed (${error.code}) ${error.message}');
      return fallback;
    }
  }
}
