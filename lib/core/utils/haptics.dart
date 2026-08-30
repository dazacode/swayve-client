import 'dart:io';

import 'package:flutter/services.dart';

/// Touch feedback for transport controls.
///
/// A phone player is used without looking at it — in a pocket, on a run, half
/// asleep — so the taps that change what you're hearing confirm themselves
/// physically. Desktop has no haptics engine, so every call there is skipped
/// rather than dropped into a platform channel that will only warn about it.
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
  /// registered. Heavier than [press] because this is the one moment the
  /// phone confirms it *gained* something rather than that it heard you.
  static void success() {
    if (_supported) HapticFeedback.heavyImpact();
  }

  const Haptics._();
}
