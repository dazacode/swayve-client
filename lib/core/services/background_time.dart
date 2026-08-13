/// The few seconds iOS lends an app after it leaves the screen.
///
/// A sync used to stop the moment the app was backgrounded. That is the right
/// *end* — a suspended app cannot hold a socket open, and a transfer frozen
/// mid-file comes back looking like a computer that went away — but it was
/// happening far too early. iOS does not suspend an app the instant it is
/// backgrounded; it suspends it when the app stops asking not to be, and
/// `beginBackgroundTask` is how an app asks. That is worth roughly half a
/// minute: several more songs, and a Live Activity whose progress bar visibly
/// moves for as long as anybody is likely to be looking at it.
///
/// The time is borrowed and iOS takes it back on its own schedule, which is
/// what [onExpiring] is for. There is no way to keep it, and nothing here
/// pretends otherwise: when the call comes, the sync stops cleanly and the Lock
/// Screen says so.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Borrowed background execution time, or a no-op everywhere it doesn't exist.
class BackgroundTime {
  BackgroundTime({VoidCallback? onExpiring}) : _onExpiring = onExpiring {
    if (Platform.isIOS) {
      _channel.setMethodCallHandler(_handle);
    }
  }

  /// Shares the Live Activity's channel. The two belong to the same moment —
  /// the app going off screen with work still running — and a second channel
  /// would mean a second native file, which on a project whose Xcode target
  /// list is maintained by hand is a real cost for no gain.
  static const MethodChannel _channel =
      MethodChannel('dev.seanmusic.music_sync/sync_activity');

  final VoidCallback? _onExpiring;

  bool _held = false;
  bool get isHeld => _held;

  Future<void> _handle(MethodCall call) async {
    if (call.method != 'backgroundTimeExpiring') return;
    _held = false;
    _onExpiring?.call();
  }

  /// Asks for the time. Returns false when there is none to be had — every
  /// platform but iOS, and an iOS that declined.
  Future<bool> hold() async {
    if (!Platform.isIOS || _held) return _held;
    try {
      _held = await _channel.invokeMethod<bool>('holdBackgroundTime') ?? false;
    } on MissingPluginException {
      _held = false;
    } catch (error) {
      debugPrint('Background time: could not be held ($error)');
      _held = false;
    }
    return _held;
  }

  /// Gives it back, which is required rather than polite: an app that keeps
  /// asking for background time it is not using gets less of it next time.
  Future<void> release() async {
    if (!Platform.isIOS || !_held) return;
    _held = false;
    try {
      await _channel.invokeMethod<void>('releaseBackgroundTime');
    } on MissingPluginException {
      // Nothing was ever held.
    } catch (error) {
      debugPrint('Background time: could not be released ($error)');
    }
  }
}
