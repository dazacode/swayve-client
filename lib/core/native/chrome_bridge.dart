import 'dart:async';

import 'package:flutter/services.dart';

/// How much of the screen a presentation claims, in the order that decides
/// which one wins when more than one is open at once — see [ChromeBridge]'s
/// own doc comment for why that can happen.
enum ChromePresentationKind {
  /// A small action sheet or menu — [showAdaptiveMenu] on Apple platforms.
  /// Sits above everything but doesn't claim the whole screen, so native
  /// chrome recedes (dims) rather than disappearing, the way a real
  /// `UIAlertController` action sheet dims what's behind it.
  popover,

  /// A large modal sheet — Now Playing, sound tuner, pairing — that covers
  /// the whole screen underneath a shrinking, rounded parent. Native chrome
  /// hides entirely: there is nothing of the shell left visible for it to
  /// sit on top of.
  sheet,

  /// The full player, treated as its own destination rather than a sheet
  /// over the shell. Hides native chrome exactly like [sheet] — the
  /// distinction exists so a future refinement (e.g. keeping the accessory
  /// visible under an ordinary sheet) has somewhere to hang a different rule
  /// without touching the sheet case.
  immersive,
}

/// The Dart half of `ChromeCoordinator.swift` — tells native which of the
/// app's presentation states is current, so the native tab bar and its
/// accessory can recede or hide in step with whatever Flutter is showing.
///
/// This exists because native chrome (the `UITabBarController` and its
/// `bottomAccessory`) lives entirely outside Flutter's own `Navigator` — see
/// `ios/Runner/SceneDelegate.swift`'s own doc comment for why — so a
/// Flutter-only route (an action sheet, a modal sheet) has no way to reach
/// it on its own. Without this bridge, every one of those presentations
/// leaves the tab bar sitting fully visible on top of them.
///
/// [push]/[pop] are called from the two places every sheet/menu presentation
/// in this app already funnels through — `AppNavigator`'s modal `openX`
/// methods in `router.dart`, and `showAdaptiveMenu` in
/// `core/widgets/adaptive.dart` — so no individual feature screen ever calls
/// this class directly. A stack, not a single state, because presentations
/// nest: Now Playing (`immersive`) can host a queue sheet or sleep-timer menu
/// (`popover`) on top of it, and the *effective* visibility while both are
/// open has to stay whatever the stricter one already demanded, not loosen
/// back to the newer, weaker entry.
///
/// On iOS below 26, and on every non-Apple platform, there is no chrome
/// coordinator and no channel registered for it. Nothing here checks the OS
/// version or platform first — following the same idiom
/// `NativeTabBarBridge`/`NativePlayerStateBridge` already use — [push]/[pop]
/// just make the call and swallow [MissingPluginException] as "feature not
/// present".
abstract final class ChromeBridge {
  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/chrome',
  );

  static final List<ChromePresentationKind> _stack = <ChromePresentationKind>[];

  /// The last state actually sent, so a push/pop that doesn't change the
  /// *effective* visibility (e.g. a second popover opening while one is
  /// already up) doesn't spam the channel with a redundant call.
  static String? _lastSent;

  /// Declares that a presentation of `kind` is now on screen. Call right
  /// before actually presenting it (pushing the route / showing the sheet),
  /// paired with a [pop] in a `finally` once it's dismissed — see
  /// `AppNavigator.openNowPlaying` for the pattern.
  static void push(ChromePresentationKind kind) {
    _stack.add(kind);
    _sync();
  }

  /// Declares that the most recently pushed presentation is gone. Must be
  /// paired 1:1 with a [push] — callers get this for free by wrapping the
  /// `await` on the route's own future in `try`/`finally`.
  static void pop() {
    if (_stack.isNotEmpty) _stack.removeLast();
    _sync();
  }

  /// The last keyboard-visibility value actually sent, so `app.dart` calling
  /// this on every rebuild (it's read straight off `MediaQuery`, the same
  /// "safe to call from build" idiom `applySystemBarsForGround` already
  /// uses) doesn't spam the channel with a redundant call each frame.
  static bool? _lastKeyboardVisible;

  /// Reports whether the keyboard is currently on screen. Kept separate from
  /// [push]/[pop]'s presentation stack rather than folded into it: the
  /// keyboard isn't a presentation of its own, and native doesn't yet change
  /// chrome visibility for it — see `ChromeCoordinator.swift`'s own doc
  /// comment on `setKeyboardVisible` for the current, narrower scope.
  static void setKeyboardVisible(bool visible) {
    if (_lastKeyboardVisible == visible) return;
    _lastKeyboardVisible = visible;
    unawaited(
      _channel
          .invokeMethod<void>('setKeyboardVisible', visible)
          .catchError((Object _) {}),
    );
  }

  static void _sync() {
    final state = _effectiveState();
    if (state == _lastSent) return;
    _lastSent = state;
    unawaited(
      _channel
          .invokeMethod<void>('setVisibility', <String, Object?>{
            'state': state,
            'animated': true,
          })
          .catchError((Object _) {}),
    );
  }

  /// The strictest entry on the stack wins: `immersive`/`sheet` both hide
  /// chrome outright, `popover` only dims it, and an empty stack is
  /// `normal`. See [ChromePresentationKind]'s own doc comments for what each
  /// one means on the native side.
  static String _effectiveState() {
    if (_stack.isEmpty) return 'normal';
    if (_stack.contains(ChromePresentationKind.immersive) ||
        _stack.contains(ChromePresentationKind.sheet)) {
      return 'hidden';
    }
    return 'recede';
  }

  /// Queries native's *actually applied* state, not just what Dart last
  /// sent — used by the launch/chrome integration test to catch a channel
  /// call that succeeded without the corresponding animation actually
  /// running, the same kind of gap a prior real-device crash on this
  /// project went unnoticed by code review alone.
  ///
  /// Returns null on iOS below 26, on every non-Apple platform, or if native
  /// hasn't answered — all indistinguishable from here, and none of them
  /// this method's problem to tell apart.
  static Future<String?> debugCurrentState() async {
    try {
      return await _channel.invokeMethod<String>('debugCurrentState');
    } catch (_) {
      return null;
    }
  }
}
