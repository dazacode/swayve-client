import 'dart:async';

import 'package:flutter/foundation.dart';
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

  /// A pushed page that wants the screen to itself without giving up the
  /// playing track: the album and artist posters. The tab bar row goes away
  /// and the mini-player accessory stays.
  ///
  /// This one is not on the same axis as the three above, and that is the
  /// whole reason it is called out here rather than slotted into their
  /// ordering. Those three answer "how much should the chrome recede",
  /// which is a ladder. This answers "should the tab bar row be there at
  /// all", which is independent: an action sheet opened on an album page has
  /// to dim the chrome *and* leave the bar hidden, and any single ladder
  /// containing all four gets one of those two cases wrong. So
  /// [ChromeBridge] tracks it on its own axis and sends it over its own
  /// channel method — see [ChromeBridge._syncMinimized].
  focused,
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
/// [enter]/[leave] are driven by [ChromeRouteObserver], installed on the root
/// navigator and on each of the four tab navigators, so *every* route the app
/// pushes is classified whether or not the screen that pushed it knows this
/// class exists. That is the point of the observer, and it replaced an
/// arrangement where each presentation opted in by hand: the opt-in version
/// covered the four `AppNavigator` modals and `showAdaptiveMenu`, missed
/// `showAdaptiveConfirm` and `showAdaptivePrompt` entirely, and needed four
/// more sheets wired individually — which meant any sheet added anywhere in
/// the app silently regressed to a fully visible tab bar sitting on top of
/// it.
///
/// A set of entries, not a single state, because presentations nest: Now
/// Playing (`immersive`) can host a queue sheet or sleep-timer menu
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

  /// What is on screen, keyed by the object that put it there — a [Route],
  /// in every case that goes through [ChromeRouteObserver].
  ///
  /// Keyed rather than a plain stack because entries do not reliably leave in
  /// the order they arrived once more than one `Navigator` is feeding this.
  /// The root navigator and each of the four tab navigators all report here,
  /// and a sheet presented from the root can outlive a page pushed inside a
  /// tab after it. A bare `removeLast()` would then retire the wrong entry
  /// and leave the chrome stuck in a state nothing on screen asked for.
  static final Map<Object, ChromePresentationKind> _entries =
      <Object, ChromePresentationKind>{};

  /// The last state actually sent, so an enter/leave that doesn't change the
  /// *effective* visibility (e.g. a second popover opening while one is
  /// already up) doesn't spam the channel with a redundant call.
  static String? _lastSent;

  /// As [_lastSent], for the independent minimize axis.
  static bool? _lastMinimized;

  /// Declares that `token` has put a presentation of `kind` on screen.
  ///
  /// Callers do not normally reach for this: [ChromeRouteObserver] calls it
  /// for every route the app pushes, which is what makes the policy something
  /// a new screen cannot forget to opt into. It stays public for the one
  /// thing an observer cannot see — a presentation that is not a route.
  static void enter(Object token, ChromePresentationKind kind) {
    if (_entries[token] == kind) return;
    _entries[token] = kind;
    _sync();
  }

  /// Declares that whatever `token` put on screen is gone. Safe to call for a
  /// token that was never entered.
  static void leave(Object token) {
    if (_entries.remove(token) == null) return;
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
    _syncVisibility();
    _syncMinimized();
  }

  static void _syncVisibility() {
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

  /// The minimize axis — see [ChromePresentationKind.focused] for why it is
  /// an axis rather than a fourth rung of [_effectiveState]'s ladder.
  static void _syncMinimized() {
    final minimized = _entries.values.contains(ChromePresentationKind.focused);
    if (minimized == _lastMinimized) return;
    _lastMinimized = minimized;
    unawaited(
      _channel
          .invokeMethod<void>('setTabBarMinimized', minimized)
          .catchError((Object _) {}),
    );
  }

  /// The strictest entry wins: `immersive`/`sheet` both hide chrome outright,
  /// `popover` only dims it, and nothing on screen is `normal`.
  /// [ChromePresentationKind.focused] is deliberately absent — it is not on
  /// this ladder at all. See [ChromePresentationKind]'s own doc comments.
  static String _effectiveState() {
    final kinds = _entries.values;
    if (kinds.contains(ChromePresentationKind.immersive) ||
        kinds.contains(ChromePresentationKind.sheet)) {
      return 'hidden';
    }
    if (kinds.contains(ChromePresentationKind.popover)) return 'recede';
    return 'normal';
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

  /// The minimize axis's counterpart to [debugCurrentState], and null in all
  /// the same circumstances.
  static Future<bool?> debugMinimized() async {
    try {
      return await _channel.invokeMethod<bool>('debugMinimized');
    } catch (_) {
      return null;
    }
  }

  /// Drops every entry. Only for tests — nothing in the app has a reason to
  /// declare that whatever is on screen is no longer there.
  @visibleForTesting
  static void resetForTesting() {
    _entries.clear();
    _lastSent = null;
    _lastMinimized = null;
    _lastKeyboardVisible = null;
  }
}
