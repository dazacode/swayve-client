import 'dart:async';

import 'package:flutter/services.dart';

/// The Dart half of `NativeTabBarBridge.swift` — talks to iOS 26's real
/// `UITabBarController` when one exists, and is a complete no-op everywhere
/// else.
///
/// On iOS below 26, and on every non-Apple platform, there is no native tab
/// bar and no channel registered for it. Nothing here checks the OS version
/// or the platform first: [setSelectedIndex] just makes the call and
/// swallows [MissingPluginException] as "feature not present", following the
/// same idiom `ReduceMotionSignal` and `SyncActivityBridge`'s Dart side
/// already use for a native surface that may or may not exist. That is
/// deliberate — the whole point of the pattern is that Dart never has to
/// know in advance whether the native side is listening.
///
/// [register]/[unregister] deliberately mirror `ShellNavigation.registerTabs`/
/// `unregisterTabs` rather than exposing a bare settable field, and for the
/// same reason those guard by owner identity: `MobileShell` can remount —
/// see `ShellNavigation`'s own doc comments for the confirmed,
/// non-hypothetical case — and Flutter builds the replacement shell's
/// `initState` before running the outgoing shell's `dispose`. An unguarded
/// clear from the outgoing (already-superseded) instance would otherwise
/// blank out the replacement's handler moments after it registered it,
/// leaving native tab taps with nowhere to go for the rest of the process.
abstract final class NativeTabBarBridge {
  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/native_tab_bar',
  );

  static bool _handlerInstalled = false;
  static Object? _owner;
  static void Function(int index)? _onNativeTabSelected;

  /// Tells native which tab Flutter is now showing, so `UITabBar`'s own
  /// highlighted item stays in sync when Flutter changes tab on its own —
  /// a Dart tab-bar tap, or `ShellNavigation.goToTab` from elsewhere.
  ///
  /// Fire-and-forget: there is nothing useful to do with a failure here
  /// beyond what swallowing it already does. A native side that isn't
  /// listening (feature absent) and a native side that is listening but
  /// declines to update its own decoration are indistinguishable from here,
  /// and neither is this app's problem to solve — the native `UITabBar` is
  /// cosmetic, not a second source of truth for which page is showing.
  static void setSelectedIndex(int index) {
    unawaited(
      _channel
          .invokeMethod<void>('setSelectedIndex', {'index': index})
          .catchError((Object _) {}),
    );
  }

  /// Puts `value` in the badge on native tab `index`, or clears it when
  /// `value` is null.
  ///
  /// The Dart-drawn bar has always carried the number of songs still waiting
  /// to be fetched on the Library tab (`MobileShell`'s own `_Badge`), and that
  /// number disappeared entirely the moment iOS 26's native bar took over —
  /// leaving somebody mid-sync with nothing along the bottom edge to say
  /// anything was still on its way. This is how it comes back, drawn by
  /// `UITabBarItem.badgeValue` rather than by us.
  ///
  /// Takes the text rather than a count, because `badgeValue` is text and
  /// because deciding what a badge can legibly hold — "99+" past a hundred —
  /// is a question about the bar, which the shell that draws the other bar has
  /// already answered. Passing the number would mean answering it twice, in
  /// two languages.
  ///
  /// Fire-and-forget for exactly the reasons [setSelectedIndex] is: see its
  /// own doc comment.
  static void setBadge(int index, String? value) {
    unawaited(
      _channel
          .invokeMethod<void>('setBadge', <String, Object?>{
            'index': index,
            'value': value,
          })
          .catchError((Object _) {}),
    );
  }

  /// Called by the current shell's `initState` to learn when a person taps
  /// the *native* tab bar directly — one of iOS 26's four blank tabs, per
  /// `SceneDelegate.swift`'s own doc comment.
  ///
  /// `owner` should be the calling `State` itself, exactly as callers pass
  /// themselves to `ShellNavigation.register`. The method-call handler is
  /// installed the first time only; it always calls whichever `handler` is
  /// current, so a later shell replacing an earlier one is just a new value
  /// here, not a second handler stacked on top of the first.
  static void register(Object owner, void Function(int index) handler) {
    _owner = owner;
    _onNativeTabSelected = handler;
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler(_handle);
  }

  /// Called by the shell's `dispose`. Clears the handler only if `owner` is
  /// still the one currently registered — see this class's own doc comment
  /// for why an unguarded clear is unsafe across a shell remount.
  static void unregister(Object owner) {
    if (_owner != owner) return;
    _owner = null;
    _onNativeTabSelected = null;
  }

  static Future<void> _handle(MethodCall call) async {
    if (call.method != 'onTabSelected') return;
    final index = call.arguments as int?;
    if (index != null) _onNativeTabSelected?.call(index);
  }

  /// Whether the real 4-tab native shell exists for *this* run — iOS 26+, and
  /// only once `SceneDelegate.installNativeTabBar` actually ran and created
  /// this channel — rather than `MobileShell` guessing from the OS version on
  /// its own.
  ///
  /// This is a pull, not a push, and deliberately so. Native's
  /// `installNativeTabBar` runs synchronously inside
  /// `scene(willConnectTo:)`, moments after Flutter's implicit engine is
  /// created — but Dart's own `main()` still has real async work to do
  /// (`DeviceIdentity.load`, `LibraryStore.reload()`, ...) before `runApp`
  /// ever runs, and `MobileShell.initState` later still. So by the time
  /// anything here could ask, native's handler is essentially guaranteed to
  /// already be registered. A native push arriving before Dart's own handler
  /// was registered could be silently dropped; Dart asking after it is
  /// already listening for the reply has no such race.
  ///
  /// Swallows failure exactly like the rest of this bridge: on iOS below 26,
  /// and on every non-Apple platform, `installNativeTabBar` never ran, this
  /// channel was never created, and `invokeMethod` throws
  /// [MissingPluginException] — which reads as `false`, the same "feature not
  /// present" answer a real "no" would give.
  static Future<bool> isActive() async {
    try {
      final result = await _channel.invokeMethod<bool>('isActive');
      return result == true;
    } catch (_) {
      return false;
    }
  }
}
