import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'level_meter.dart';
import '../services/sound_controller.dart';

/// Turns raw, ~30Hz level readings into motion.
///
/// [SoundController.levelChanges] reports a fresh number roughly every
/// buffer, which is too fast and too jagged to draw directly — sampled at
/// that rate, even steady music looks like flicker rather than a level. A
/// meter needs an envelope: rise quickly enough that a beat still reads as
/// sudden, fall slowly enough that the motion between beats is a decay rather
/// than a stutter. That shaping happens once, here, in Dart — the same reason
/// the filters themselves are designed in Dart rather than four times
/// natively: one place to get the feel right, not four to keep in step.
///
/// Only subscribes to the native stream while [activate] outnumbers
/// [deactivate] — see their doc comments. Nobody watching means no native
/// metering work at all, the same discipline the route channel already
/// keeps.
class LevelEnvelope extends ChangeNotifier {
  LevelEnvelope({required SoundController sound}) : _sound = sound;

  final SoundController _sound;
  StreamSubscription<LevelReading>? _subscription;
  int _activations = 0;

  double _overall = 0;
  List<double> _bands = const [];

  /// Overall loudness, smoothed, roughly 0–1. Zero when nothing is
  /// listening or nothing is playing.
  double get overall => _overall;

  /// Per-band loudness, smoothed, same units as [overall]. Empty when the
  /// platform doesn't report bands — see [SoundEngineInfo.maxLevelBands].
  List<double> get bands => _bands;

  double bandAt(int index) =>
      index >= 0 && index < _bands.length ? _bands[index] : 0;

  bool get isActive => _activations > 0;

  /// How quickly the envelope catches up to a reading that's louder than
  /// where it already is. Close to 1: a beat should look sudden, not eased
  /// in.
  static const double _attack = 0.65;

  /// How quickly it settles back down after a reading that's quieter.
  /// Well under [_attack] on purpose — the fall is what a person actually
  /// watches between beats, and a fall as fast as the rise reads as noise
  /// rather than as decay.
  static const double _release = 0.18;

  /// Call from `initState`/`didChangeDependencies`. Balanced by exactly one
  /// [deactivate] — a widget that activates twice (e.g. once for the ambient
  /// disc, once for the full-screen stage, both open at once) must call this
  /// twice, and the stream stays open until both let go.
  void activate() {
    _activations++;
    if (_activations > 1) return;
    _subscription = _sound.levelChanges().listen(_onReading);
  }

  void deactivate() {
    if (_activations == 0) return;
    _activations--;
    if (_activations > 0) return;
    unawaited(_subscription?.cancel());
    _subscription = null;
    // Rest at silence rather than freezing on the last reading — a paused
    // track should show a flat line, not the beat it stopped on.
    _overall = 0;
    _bands = const [];
    notifyListeners();
  }

  void _onReading(LevelReading reading) {
    _overall = _settle(_overall, reading.overall.clamp(0, 1.4));

    final bandCount = reading.bands.length;
    if (bandCount == 0) {
      _bands = const [];
    } else {
      final settled = List<double>.filled(bandCount, 0);
      for (var i = 0; i < bandCount; i++) {
        final previous = i < _bands.length ? _bands[i] : 0.0;
        settled[i] = _settle(previous, reading.bandAt(i).clamp(0, 1.4));
      }
      _bands = settled;
    }
    notifyListeners();
  }

  double _settle(double current, double target) {
    final coefficient = target > current ? _attack : _release;
    final next = current + (target - current) * coefficient;
    return math.max(0, next);
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}
