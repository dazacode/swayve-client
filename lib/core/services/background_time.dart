/// Permission to keep working after the app leaves the screen.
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
///
/// **Android is not a loan.** There it starts a `dataSync` foreground service,
/// which has no clock on it, so [hold] answers yes and [onExpiring] is never
/// called — the transfer simply carries on and the notification keeps counting.
/// The two are behind one method because the caller's question is the same
/// either way ("may I keep going?"); only the answer's durability differs.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Borrowed background execution time, or a no-op everywhere it doesn't exist.
class BackgroundTime {
  BackgroundTime({VoidCallback? onExpiring}) : _onExpiring = onExpiring {
    if (_hasNativeSide) {
      _channel.setMethodCallHandler(_handle);
    }
  }

  /// The platforms with a bridge answering on the other end.
  static bool get _hasNativeSide => Platform.isIOS || Platform.isAndroid;

  /// Shares the Live Activity's channel. The two belong to the same moment —
  /// the app going off screen with work still running — and a second channel
  /// would mean a second native file, which on a project whose Xcode target
  /// list is maintained by hand is a real cost for no gain.
  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/sync_activity',
  );

  final VoidCallback? _onExpiring;

  bool _held = false;
  bool get isHeld => _held;

  Future<void> _handle(MethodCall call) async {
    if (call.method != 'backgroundTimeExpiring') return;
    _held = false;
    _onExpiring?.call();
  }

  /// Asks to keep running. Returns false when the answer is no — Windows, an
  /// iOS that declined, and an Android that would not start the service.
  Future<bool> hold() async {
    if (!_hasNativeSide || _held) return _held;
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
    if (!_hasNativeSide || !_held) return;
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
