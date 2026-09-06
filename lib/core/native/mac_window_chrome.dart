import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';

/// What the Mac's window chrome is covering, measured by AppKit — the Dart
/// half of `WindowChromeBridge` in `macos/Runner/MainFlutterWindow.swift`.
///
/// The window is drawn with `fullSizeContentView`, so Flutter owns every pixel
/// of it including the strip the titlebar sits in. That is what makes the
/// window one unbroken surface instead of an app under a grey bar, and it is
/// why these two numbers have to exist: the titlebar is still there, still
/// drags the window, and still holds three buttons that Flutter will happily
/// lay a Skip button out underneath.
///
/// Two values rather than one because they are cleared in different
/// directions and by different widgets:
///
/// * [titlebarInset] is vertical, and folds into `MediaQuery.padding.top` in
///   `app.dart` — the same one-publish-point trick `ChromeBridge.chromeInset`
///   already plays at the bottom edge, for the same reason: every
///   `SafeArea(top: true)` in the app then clears the titlebar without having
///   been told this class exists.
/// * [trafficLightInset] is horizontal, and only `DesktopTopBar` reads it,
///   because the desktop shell is the one screen that deliberately *does*
///   draw into the titlebar strip rather than below it.
///
/// Both are zero on every other platform and stay zero: nothing sends them,
/// which is the same way this app treats every native surface that may not be
/// there (see `NativeNowPlayingRelay`'s doc comment on the idiom).
///
/// **Both are zero in full screen, and getting there took correcting a wrong
/// guess.** The titlebar genuinely collapses — macOS hides it, AppKit's own
/// `contentLayoutRect` says so, and a hardcoded 28 would have left a dead band
/// across the top of a full-screen window. That is the specific bug that makes
/// the fixed constant not worth its simplicity.
///
/// The buttons do *not* leave, which is the part that had to be observed
/// rather than assumed: in full screen AppKit moves the cluster into the
/// titlebar accessory that slides down with the menu bar, so it stays
/// unhidden and its frame still reads the same 69pt it does in a window. The
/// native side therefore reports zero when there is no titlebar rather than
/// when the buttons are hidden — see `WindowChromeBridge`. What is being asked
/// is whether anything is drawn over the app's top-left corner, and only the
/// titlebar answers that.
abstract final class MacWindowChrome {
  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/window_chrome',
  );

  /// How far down the window the titlebar reaches, in logical pixels.
  static final ValueNotifier<double> titlebarInset = ValueNotifier<double>(0);

  /// How far in from the leading edge the close/minimise/zoom cluster
  /// reaches, in logical pixels. This is the whole cluster's right edge, not
  /// one button's width, so a widget clearing it needs no arithmetic beyond
  /// its own padding.
  static final ValueNotifier<double> trafficLightInset = ValueNotifier<double>(
    0,
  );

  static bool _listening = false;

  /// Installs the handler and asks for a first measurement.
  ///
  /// Both halves are needed. Native publishes on every notification that can
  /// move either number, but its first push happens during window setup and
  /// would be dropped by an engine with no handler attached yet; and a single
  /// startup read would be stale the moment somebody pressed the green button.
  ///
  /// Idempotent, and safe to call on any platform: where nothing implements
  /// the channel the read throws [MissingPluginException], which means "no
  /// window chrome here" and leaves both notifiers at zero.
  static void listen() {
    if (_listening) return;
    _listening = true;

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'insets') {
        _apply(call.arguments);
      }
    });

    unawaited(_read());
  }

  static Future<void> _read() async {
    try {
      _apply(await _channel.invokeMethod<Map<Object?, Object?>>('read'));
    } on MissingPluginException {
      // Every platform that is not macOS. Not an error, and not logged as
      // one — the zero defaults are the correct answer here.
    } on PlatformException catch (error) {
      Log.warn(
        LogSubsystem.ui,
        'Could not read macOS window chrome insets',
        data: {'error': error.message ?? error.code},
      );
    }
  }

  static void _apply(Object? arguments) {
    if (arguments is! Map) return;
    // Guarded rather than assigned: `ValueNotifier` notifies on every set,
    // and native republishes on each resize notification — which arrives
    // continuously while a window is being dragged by its corner, where
    // neither of these numbers changes at all.
    final titlebar = (arguments['titlebar'] as num?)?.toDouble() ?? 0;
    final trafficLights = (arguments['trafficLights'] as num?)?.toDouble() ?? 0;
    final moved =
        titlebar != titlebarInset.value ||
        trafficLights != trafficLightInset.value;
    if (titlebar != titlebarInset.value) titlebarInset.value = titlebar;
    if (trafficLights != trafficLightInset.value) {
      trafficLightInset.value = trafficLights;
    }

    // Native geometry, into the app's own log, for `chromeDebug`'s reason on
    // the iOS side: these two numbers decide where the top of every screen
    // is, they come from a framework Dart cannot query, and the alternative
    // way to find out what they were is to measure a screenshot. Only on a
    // change, so entering full screen writes one line and dragging a window
    // by its corner writes none.
    if (moved) {
      Log.info(
        LogSubsystem.ui,
        'macOS window chrome measured',
        data: {'titlebar': titlebar, 'trafficLights': trafficLights},
      );
    }
  }

  /// Puts both notifiers back to "no chrome", for tests that need a clean
  /// starting point — they are process-wide statics, so one test's
  /// measurement is otherwise the next one's starting state.
  @visibleForTesting
  static void resetForTest() {
    titlebarInset.value = 0;
    trafficLightInset.value = 0;
    _listening = false;
  }
}
