import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Touch feedback for transport controls.
///
/// A phone player is used without looking at it — in a pocket, on a run, half
/// asleep — so the taps that change what you're hearing confirm themselves
/// physically. Desktop has no haptics engine, so every call there is skipped
/// rather than dropped into a platform channel that will only warn about it.
///
/// Flutter's own [HapticFeedback] answers `lightImpact`/`mediumImpact`/
/// `heavyImpact`/`selectionClick` — real `UIImpactFeedbackGenerator` styles
/// and `UISelectionFeedbackGenerator`, but nothing maps to iOS's `.soft`/
/// `.rigid` impact, and nothing reaches `UINotificationFeedbackGenerator` at
/// all — a genuinely different pattern for "the app just told you something
/// happened" rather than "a tap landed". [_HapticsBridge] answers those
/// through a small native channel instead of approximating them with the
/// wrong generator; everywhere except iOS it does nothing; and [success]
/// falls back to Flutter's own `heavyImpact` there rather than being lost.
abstract final class Haptics {
  static final bool _supported = Platform.isIOS || Platform.isAndroid;

  /// Play, pause, skip — anything that changes playback.
  static void tap() {
    if (_supported) HapticFeedback.lightImpact();
  }

  /// Toggling a mode on or off: shuffle, repeat, a sleep timer.
  static void toggle() {
    if (_supported) HapticFeedback.selectionClick();
  }

  /// Opening a context menu from a long press.
  static void press() {
    if (_supported) HapticFeedback.mediumImpact();
  }

  /// A significant success — a library finished pairing, not just a tap that
  /// registered. Apple's own pattern for exactly this is
  /// `UINotificationFeedbackGenerator.notificationOccurred(.success)`, which
  /// feels distinct in the hand from a hard tap; on iOS this reaches that
  /// generator through [_HapticsBridge] rather than approximating it with
  /// `heavyImpact`, which is what this fell back to before that bridge
  /// existed. Android has no equivalent generator, so `heavyImpact` remains
  /// the honest answer there.
  static void success() {
    if (!_supported) return;
    if (Platform.isIOS) {
      _HapticsBridge.notification('success');
      return;
    }
    HapticFeedback.heavyImpact();
  }

  const Haptics._();
}

/// The native half of [Haptics] — reachable only on iOS, where Flutter's own
/// `HapticFeedback` has the gap described on that class.
abstract final class _HapticsBridge {
  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/haptics',
  );

  static void notification(String type) {
    unawaited(
      _channel
          .invokeMethod<void>('notification', {'type': type})
          .catchError((_) {}),
    );
  }
}
