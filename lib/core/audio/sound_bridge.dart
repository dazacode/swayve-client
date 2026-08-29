/// The one seam between the Dart brain and each operating system's audio.
///
/// Everything above this file is universal: the filters are designed, the
/// headroom is worked out and the profile is chosen in Dart, identically on
/// every platform. Everything below it is the smallest native shim that will
/// run those numbers — an audio tap on iOS, an audio graph on Windows, an
/// ExoPlayer audio processor on Android.
///
/// The contract is deliberately narrow. Native code receives a designed program
/// and executes it; it never decides how the app should sound. That's what
/// keeps the three platforms from drifting apart, and what lets the maths be
/// tested on a machine with no audio hardware at all.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'dsp_chain.dart';
import 'level_meter.dart';
import 'output_route.dart';

/// What the native side reported about itself.
class SoundEngineInfo {
  const SoundEngineInfo({
    required this.available,
    this.name = 'None',
    this.maxBands = 0,
    this.runsChain = false,
    this.precisionBits = 0,
    this.hardwareSampleRate,
    this.supportsLevels = false,
    this.maxLevelBands = 0,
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

  /// True when this platform runs the whole shared chain — level, bands,
  /// crossfeed, limiter — rather than only the parts of it the operating
  /// system's own effect happens to offer.
  ///
  /// Reported by the platform rather than assumed by the app, so that a
  /// half-implemented port is described accurately instead of being flattered
  /// by a version check somewhere in Dart.
  final bool runsChain;

  /// Precision of the arithmetic the samples pass through, in bits. 64 means
  /// the native runner is working in double, which is the whole point of
  /// running our own filters rather than handing gains to a system effect.
  final int precisionBits;

  /// The rate the output hardware is currently running at, when known.
  final double? hardwareSampleRate;

  /// Whether this platform can run a [LevelMeterProgram] and push readings
  /// back over [SoundBridge.levelChanges]. False on a build that hasn't
  /// ported the level tap yet — see the package doc comment's "Adding a
  /// platform" section, which this follows exactly: a platform that can't do
  /// this yet answers honestly rather than the app guessing from a version
  /// check.
  final bool supportsLevels;

  /// How many bands [LevelReading.bands] will actually carry on this
  /// platform. Independent of [kLevelBandCount] so a platform that only
  /// reports [overallLevel]-style loudness, with no band split at all, can
  /// say so with `0` rather than padding a list with zeros that look like
  /// silence in every band.
  final int maxLevelBands;

  /// One line for the settings screen: what is doing the work, and how well.
  String get detail {
    if (!available) return name;
    if (!runsChain) return '$name — equaliser only';
    if (precisionBits <= 0) return name;
    return '$name — $precisionBits-bit';
  }

  SoundEngineInfo copyWith({double? hardwareSampleRate}) => SoundEngineInfo(
        available: available,
        name: name,
        maxBands: maxBands,
        runsChain: runsChain,
        precisionBits: precisionBits,
        hardwareSampleRate: hardwareSampleRate ?? this.hardwareSampleRate,
        supportsLevels: supportsLevels,
        maxLevelBands: maxLevelBands,
      );

  static SoundEngineInfo fromMap(Map<Object?, Object?>? map) {
    if (map == null) return SoundEngineInfo.none;
    return SoundEngineInfo(
      available: map['available'] == true,
      name: (map['engine'] as String?) ?? 'Native',
      maxBands: (map['maxBands'] as int?) ?? 0,
      runsChain: map['runsChain'] == true,
      precisionBits: (map['precisionBits'] as int?) ?? 0,
      hardwareSampleRate: (map['sampleRate'] as num?)?.toDouble(),
      supportsLevels: map['supportsLevels'] == true,
      maxLevelBands: (map['maxLevelBands'] as int?) ?? 0,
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

  static const EventChannel _levelsChannel =
      EventChannel('dev.seanmusic.music_sync/sound_levels');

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

  /// Turns the chain on or off without discarding its settings.
  Future<void> setEnabled(bool enabled) => _guard(
        () => _channel.invokeMethod<void>('setEnabled', {'enabled': enabled}),
        fallback: null,
      );

  /// Sends a designed program down to the native side.
  ///
  /// One payload, and it is nothing but numbers: a level, a flat run of biquad
  /// coefficients, three crossfeed constants and two limiter constants. There
  /// is no parametric description alongside them any more — there used to be,
  /// for the sake of Android's own multiband effect, and it went when Android
  /// started running these same coefficients like everywhere else. A second
  /// description of the same filter is a second thing that can disagree.
  Future<void> applyChain(SoundChain chain, {required double sampleRate}) =>
      _guard(
        () => _channel.invokeMethod<void>(
          'setChain',
          chain.design(sampleRate).toMap(),
        ),
        fallback: null,
      );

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

  /// The current output, for platforms that report it natively.
  ///
  /// Preferred over `audio_session` wherever it answers, because the native
  /// side also knows the sample rate — which `audio_session` does not, and
  /// which the filters have to be designed for.
  Future<OutputRoute?> currentRoute() => _guard(
        () async => _routeFrom(
          await _channel.invokeMapMethod<Object?, Object?>('currentRoute'),
        ),
        fallback: null,
      );

  /// Bakes a correct trim into an audio file already on disk, on platforms
  /// that can do it — see `PluginDownloader._maybeFixupAudio` for why this
  /// exists and what it corrects.
  ///
  /// Unrelated to every other method on this class: those design and run a
  /// live DSP chain, this is a one-shot file-to-file fix reached only because
  /// the AVFoundation plumbing for it already lives on the iOS side. A
  /// platform with no implementation, or a file this cannot improve, answers
  /// with `null` — not a failure, just nothing to report back.
  Future<String?> fixupAudioFile(String sourcePath, String destinationPath) =>
      _guard(
        () => _channel.invokeMethod<String>('fixupAudioFile', {
          'source': sourcePath,
          'destination': destinationPath,
        }),
        fallback: null,
      );

  /// Sends the level-meter filter bank down to the native side.
  ///
  /// Mirrors [applyChain]: nothing here but a sample rate and a flat run of
  /// biquad coefficients — see [LevelMeterProgram]. Called once at startup
  /// and again whenever the output route changes, same as the equaliser.
  Future<void> applyLevelMeter(
    LevelMeterProgram program,
  ) =>
      _guard(
        () => _channel.invokeMethod<void>('setLevelMeter', program.toMap()),
        fallback: null,
      );

  /// Level readings pushed by the platform, roughly thirty times a second.
  ///
  /// Silent — literally: no events at all — on a platform that hasn't ported
  /// the level tap ([SoundEngineInfo.supportsLevels] is false there), and
  /// while nothing is listening the native side does no metering work at
  /// all, the same discipline [_routeChannel] already keeps. Callers that
  /// want smoothed motion rather than a raw thirty-times-a-second number
  /// should read this through `LevelEnvelope`, not directly.
  Stream<LevelReading> levelChanges() => _levelsChannel
      .receiveBroadcastStream()
      .map((event) => LevelReading.fromMap(event as Map<Object?, Object?>?))
      .where((reading) => reading != null)
      .cast<LevelReading>()
      .handleError((Object error) {
    // A platform with no level stream simply never emits.
    debugPrint('Sound: level stream unavailable ($error)');
  });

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
