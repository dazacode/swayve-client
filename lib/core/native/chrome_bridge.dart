import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';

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

  /// How many logical pixels of the app's bottom edge the native chrome is
  /// currently covering, as native measures it.
  ///
  /// Native reports this rather than writing it into
  /// `additionalSafeAreaInsets`, and the reason is not stylistic — see
  /// `SceneDelegate.updateFlutterSafeArea`. The short version is that the tab
  /// bar controller is a *child* of the `FlutterViewController`, safe area
  /// propagates downwards, and an inset imposed for Flutter's benefit was
  /// therefore inherited by the native chrome that produced it: the bar lifted
  /// itself clear of a safe area nothing occupied, then measured taller, then
  /// lifted again. Reporting the number leaves each side owning its own
  /// geometry, which is the only arrangement in which that cannot happen.
  ///
  /// Zero on every platform but iOS 26, where nothing sends it — and zero is
  /// the right answer there, because on those the chrome is Flutter's own
  /// `bottomNavigationBar` and `Scaffold` already publishes its height. See
  /// `app.dart`, which folds this into `MediaQuery.padding.bottom` with a
  /// `max` so whichever mechanism is in force wins.
  static final ValueNotifier<double> chromeInset = ValueNotifier<double>(0);

  /// Installed once, lazily, by [_ensureHandler] — the channel is otherwise
  /// outbound-only and there is nothing to listen for until something has
  /// asked.
  static bool _handlerInstalled = false;

  static void _ensureHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'chromeInset':
          final value = (call.arguments as num?)?.toDouble() ?? 0;
          // Guarded rather than assigned blindly: `ValueNotifier` notifies on
          // every set, and native re-publishes on each layout pass.
          if (value != chromeInset.value) chromeInset.value = value;
        case 'chromeDebug':
          // Native geometry, into the app's own log so it reaches Diagnostics
          // and the on-device log viewer. There is no Xcode on the machine
          // this is developed on, so without this the only way to reason about
          // where the native tab bar actually is, is to measure a photograph
          // of a phone — which is how the same layout bug got misdiagnosed
          // more than once.
          //
          // `Log.info` rather than `Log.debug`: `Log.debug` is a silent no-op
          // unless verbose logging is on, and a report somebody sends after
          // seeing the bug is exactly the report that will not have had it on.
          final fields =
              (call.arguments as Map?)?.map(
                (key, value) => MapEntry(key.toString(), value),
              ) ??
              const <String, Object?>{};
          // Two kinds of report arrive here. Geometry is routine and always
          // informational. The shell invariant — native counting its own tab
          // destinations, see `SceneDelegate.assertFourTabs` — is routine only
          // while it holds; a failure is logged at WARN so it surfaces in the
          // Diagnostics report's own error section rather than needing someone
          // to notice a number inside a line of geometry. That is not
          // hypothetical: the fifth-tab bug was in the log as `tabCount=5`
          // for several builds before anybody read that far across the line.
          if (fields['reason'] == 'shellInvariant') {
            final ok = fields['ok'] == true;
            if (ok) {
              Log.info(
                LogSubsystem.ui,
                'Native shell invariant holds',
                data: fields,
              );
            } else {
              Log.warn(
                LogSubsystem.ui,
                'Native shell invariant violated — expected 4 tabs',
                data: fields,
              );
            }
          } else {
            Log.info(LogSubsystem.ui, 'Native chrome geometry', data: fields);
          }
      }
    });
  }

  /// Starts listening for the inset. Called once from `main`, before the app
  /// builds, so the first frame already has the number if native has one.
  static void listen() => _ensureHandler();

  /// Stands for "the tab shell is not on screen yet".
  static final Object _boot = Object();

  /// Keeps the chrome away until something has actually mounted the four tabs.
  ///
  /// Native builds the tab bar during `scene(_:willConnectTo:options:)`, which
  /// is long before Dart has decided what to show — so without this the bar is
  /// up, fully lit, over the launch animation and over the introduction, both
  /// of which are full-screen moments with nowhere to navigate to. A row of
  /// destinations across the bottom of a welcome screen invites somebody to
  /// leave it.
  ///
  /// Held from `main`, released by the shell that mounts the tabs, and taken
  /// back when that shell goes away.
  static void holdForBoot() => enter(_boot, ChromePresentationKind.immersive);

  /// Whichever shell currently owns the tabs, or null while none does.
  static Object? _shell;

  /// Called by the tab shell's `initState`: the four destinations now exist,
  /// so the bar that navigates them may appear.
  static void shellMounted(Object owner) {
    _shell = owner;
    leave(_boot);
  }

  /// Called by the tab shell's `dispose`, and ownership-guarded for a reason
  /// this codebase has already been bitten by once.
  ///
  /// Flutter builds a replacement shell's `initState` *before* running the
  /// outgoing shell's `dispose`, and the mobile shell is confirmed to remount
  /// exactly once — moments after the first-launch introduction hands off to
  /// it. Unguarded, the outgoing shell's `dispose` would re-hold the bar
  /// immediately after its replacement had just released it, and the tab bar
  /// would stay hidden for the rest of the process. `ShellNavigation` and
  /// `NativeTabBarBridge` both carry the same guard, for the same incident.
  static void shellDisposed(Object owner) {
    if (_shell != owner) return;
    _shell = null;
    holdForBoot();
  }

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
    _shell = null;
    _lastSent = null;
    _lastMinimized = null;
    _lastKeyboardVisible = null;
    chromeInset.value = 0;
  }
}
