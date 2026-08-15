import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

/// Keeps the Windows title bar on the same ground as the page beneath it.
///
/// Windows takes a window frame's brightness from `AppsUseLightTheme` — the
/// *system's* preference for applications — and gives an application no way to
/// say it has chosen otherwise. While this product was dark only that cost
/// nothing: the runner asked for the dark frame unconditionally and was right
/// every time. With two grounds it is wrong in both directions — a near-white
/// page under a black frame on a dark machine, and a near-black page under a
/// white one on a light machine — and the seam is at the very top of the
/// window, which is where it is least possible to miss.
///
/// The answer has to come from Dart, because Dart is the only place it exists.
/// The stored setting is a [ThemeMode], and `ThemeMode.system` — the default —
/// is not resolved into a brightness until `MaterialApp` does it, well below
/// the runner. Reading the registry natively would answer the *system's*
/// question rather than the app's, which is the bug rather than the fix.
///
/// So this sits under `MaterialApp`, reads the brightness that was actually
/// chosen, and sends it down. It follows a change of setting, a change of
/// system theme under `ThemeMode.system`, and the sunset that moves one without
/// anybody touching either.
///
/// Every other platform is a no-op. iOS and Android have no frame of their own
/// to disagree with the page, and the status bar is already handled by the
/// system UI overlay style the theme carries.
class WindowFrame extends StatefulWidget {
  const WindowFrame({super.key, required this.child});

  final Widget child;

  @override
  State<WindowFrame> createState() => _WindowFrameState();
}

class _WindowFrameState extends State<WindowFrame> {
  static const _channel = MethodChannel('dev.seanmusic.music_sync/window');

  /// Only Windows has a frame to correct, and only a real one — `kIsWeb` is
  /// checked first because `defaultTargetPlatform` reports the *host* on the
  /// web, so a browser on Windows would otherwise be sent a message no runner
  /// is listening for.
  static bool get _applies =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// The last brightness the runner was told about. Held so that the rebuilds
  /// this widget sees for every other reason — an accent change, a text scale —
  /// do not each cost a platform round trip.
  Brightness? _sent;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `Theme` is inherited, so this runs again whenever the ground changes,
    // which is exactly the event worth reacting to.
    unawaited(_send(Theme.of(context).brightness));
  }

  Future<void> _send(Brightness brightness) async {
    if (brightness == _sent || !_applies) return;
    _sent = brightness;
    try {
      await _channel.invokeMethod<void>('setFrameBrightness', {
        'dark': brightness == Brightness.dark,
      });
    } on MissingPluginException {
      // A runner built before this channel existed. The frame stays whatever
      // Windows made it, which is what it did for this app's whole life until
      // now and is not worth failing a launch over.
    } on PlatformException {
      // DwmSetWindowAttribute is refused on Windows builds older than 10
      // 20H1. Same reasoning: a title bar of the wrong colour is a blemish,
      // not a fault.
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
