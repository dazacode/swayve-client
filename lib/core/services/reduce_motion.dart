import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The real iOS "Reduce Motion" setting, read from the one place that
/// actually knows it.
///
/// `MediaQuery.disableAnimations` is meant to carry this into every widget
/// that asks — and does, on Android. On iOS the engine never wires it up at
/// all: a long-standing, still-open Flutter issue
/// (flutter/flutter#65874) means the flag stays `false` there regardless of
/// the system setting, so every `AppMotion.of` call in this app was silently
/// non-compliant for an iOS user who turned it on. `ReduceMotionBridge.swift`
/// answers the question directly instead — this class is the Dart half of
/// that bridge, merged into the app's own `MediaQuery` in `app.dart` rather
/// than read piecemeal by individual widgets.
///
/// Nothing here changes on Android, Windows or Linux: `disableAnimations`
/// already carries the truth on those platforms, so [instance] stays `false`
/// and this bridge never has anything to add — it does not race the platform
/// flag, it only covers for it where it is missing.
class ReduceMotionSignal extends ValueNotifier<bool> {
  ReduceMotionSignal._() : super(false) {
    if (!Platform.isIOS) return;
    _channel.setMethodCallHandler(_handle);
    unawaited(_query());
  }

  /// One instance for the process, the same shape as the other bridges this
  /// app keeps as simple singletons rather than routing through the provider
  /// tree — there is exactly one system setting to track, not per-screen
  /// state.
  static final ReduceMotionSignal instance = ReduceMotionSignal._();

  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/reduce_motion',
  );

  Future<void> _query() async {
    try {
      final enabled = await _channel.invokeMethod<bool>('isEnabled');
      value = enabled ?? false;
    } on MissingPluginException {
      // An iOS build without the bridge compiled in. Left at the
      // constructor's `false` default rather than guessed at further.
    } catch (error) {
      debugPrint('Reduce Motion: could not read the setting ($error)');
    }
  }

  Future<void> _handle(MethodCall call) async {
    if (call.method != 'changed') return;
    value = call.arguments as bool? ?? false;
  }
}
