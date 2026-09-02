import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoModalPopupRoute;
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show ModalBottomSheetRoute;

import '../../core/diagnostics/log.dart';
import '../../core/diagnostics/log_event.dart';
import '../../core/native/chrome_bridge.dart';

/// Decides what the native tab bar should be doing for any given route, and
/// keeps [ChromeBridge] told, without the screen behind that route having to
/// know either of them exists.
///
/// ## Why this is a policy rather than a call at each site
///
/// The native chrome lives outside Flutter's `Navigator` entirely — see
/// `ios/Runner/SceneDelegate.swift` — so a Flutter route has no way to reach
/// it on its own. The first answer to that was for each presentation to
/// declare itself: `AppNavigator`'s four modal `openX` methods and
/// `showAdaptiveMenu` bracketed themselves with `push`/`pop`, and four more
/// sheets were wired individually on top.
///
/// That answer is correct exactly as long as somebody remembers. It already
/// did not: `showAdaptiveConfirm` and `showAdaptivePrompt` were never wired,
/// so every alert and every text prompt in the app left a fully lit tab bar
/// sitting on top of it. And the failure mode for the next sheet anybody adds
/// is silent — nothing throws, nothing fails a test, the bar is just there.
///
/// So the classification moved to the routes themselves. [ChromeRouteObserver]
/// is installed on the root navigator and on each of the four tab navigators,
/// and every push and pop in the app passes through [kindOf] whether or not
/// its author had ever heard of native chrome.
///
/// ## How a route is classified
///
/// Two sources, in order:
///
/// 1. **An explicit tag**, attached by [tag] at the point the route is built.
///    `router.dart`'s two route factories use this: everything from
///    `_sheetRoute` is a [ChromePresentationKind.sheet], and `_slideRoute`
///    takes a `chrome:` argument so the album and artist pages can ask for
///    [ChromePresentationKind.focused] in one line each, at the one place
///    those pages are constructed.
/// 2. **The route's own type**, for everything the app does not build itself.
///    Every modal helper in Flutter — `showDialog`, `showModalBottomSheet`,
///    `showCupertinoModalPopup`, `showMenu` — produces some subclass of
///    `PopupRoute`, and all of them mean the same thing here: something small
///    is up, and the chrome should dim rather than disappear. Classifying by
///    the base type is what makes those free.
///
/// Anything else — an ordinary page push — is `null`, which is the common
/// case and costs nothing: the chrome stays exactly as it was, which is the
/// answer for Albums, Artists, Libraries, every Settings leaf and every
/// editor. That default is deliberate and matches what Apple's own apps do;
/// the tab bar does not vanish because you tapped into a list.
///
/// The tag is held in an [Expando] rather than on a `Route` subclass because
/// there is no one class to put it on. `_slideRoute` alone returns a
/// `CupertinoPageRoute`, a `MaterialPageRoute` or a `PageRouteBuilder`
/// depending on the platform, and `_sheetRoute` adds `CupertinoSheetRoute` to
/// that. Attaching the property to the object sidesteps four subclasses whose
/// only content would be one getter.
abstract final class ChromePolicy {
  static final Expando<ChromePresentationKind> _tags =
      Expando<ChromePresentationKind>('chromeKind');

  /// Marks `route` as wanting `kind` while it is on screen. Returns the route
  /// so it can be tagged inline in a factory's `return`.
  static Route<T> tag<T>(Route<T> route, ChromePresentationKind? kind) {
    if (kind != null) _tags[route] = kind;
    return route;
  }

  /// What `route` wants, or null for an ordinary page push that should leave
  /// the chrome alone. See this class's own doc comment for the two sources.
  static ChromePresentationKind? kindOf(Route<dynamic> route) {
    final tagged = _tags[route];
    if (tagged != null) return tagged;

    // Bottom-anchored modals hide the chrome; centred ones only dim it. The
    // dividing question is simply whether the thing being presented occupies
    // the same edge of the screen as the tab bar does.
    //
    // Both branches below are `PopupRoute`s, and classifying them together —
    // which is what this did at first — is what let the Filters sheet come up
    // with the tab bar sitting on top of its bottom row of controls, dimmed to
    // 55% and still covering them. Dimming is the right answer for an alert
    // floating in the middle of the screen, where the bar is visible but not
    // in the way; it is no answer at all for a sheet that rises from the same
    // edge the bar is anchored to.
    //
    // `showMenu`'s route is private, so it cannot be named here and falls
    // through to `popover` — which is what a menu wants anyway.
    if (route is ModalBottomSheetRoute || route is CupertinoModalPopupRoute) {
      return ChromePresentationKind.sheet;
    }
    if (route is PopupRoute) return ChromePresentationKind.popover;
    return null;
  }
}

/// Reports every route this app pushes to [ChromeBridge], so the native tab
/// bar answers Flutter's navigation without any screen asking it to.
///
/// Installed in two places, and it needs both: `MaterialApp.navigatorObservers`
/// catches everything presented over the shell (Now Playing, pairing, every
/// dialog and action sheet, since those go to the root navigator), and each of
/// `MobileShell`'s four per-tab `Navigator`s catches the pages pushed *inside*
/// a tab — which is where the album and artist posters live, and they are the
/// whole reason the in-tab half is wired at all.
///
/// **One instance per `Navigator`.** `Navigator` asserts that an observer it
/// is handed is not already serving another one, so the root and the four
/// tabs each need their own — see [rootChromeObserver] and `MobileShell`'s
/// own list. That is a constraint of the base class rather than of anything
/// here: this class holds no state at all, and entries reach [ChromeBridge]
/// keyed by the route object, so several instances reporting into it
/// concurrently is exactly the case it was built for.
class ChromeRouteObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _enter(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    ChromeBridge.leave(route);
  }

  /// A route removed without being popped — `removeRoute`, and the
  /// `popUntil` that returns a tab to its root when its own tab is tapped
  /// again. Missing this is how the chrome ends up stuck hidden on a screen
  /// that is no longer showing.
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    ChromeBridge.leave(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) ChromeBridge.leave(oldRoute);
    if (newRoute != null) _enter(newRoute);
  }

  static void _enter(Route<dynamic> route) {
    final kind = ChromePolicy.kindOf(route);
    _log('push', route, kind);
    if (kind != null) ChromeBridge.enter(route, kind);
  }

  /// Every route the app pushes, with what the policy made of it.
  ///
  /// One line, and it is the line that would have answered most of the
  /// questions this policy has already been debugged for: whether a screen
  /// that came up blank was a route at all, which navigator it went to, and
  /// whether the chrome was told anything about it. Reading that off a
  /// photograph of a phone is guesswork; reading it out of Diagnostics is not.
  ///
  /// `Log.info` rather than `Log.debug`, for the same reason the native
  /// geometry report is: `Log.debug` is a silent no-op unless verbose logging
  /// is on, and the report somebody sends after seeing a bug is exactly the
  /// one that will not have had it on.
  static void _log(
    String action,
    Route<dynamic> route,
    ChromePresentationKind? kind,
  ) {
    Log.info(
      LogSubsystem.ui,
      'Route $action',
      data: {
        'route': route.runtimeType.toString(),
        'name': route.settings.name ?? '',
        'chrome': kind?.name ?? 'unchanged',
      },
    );
  }
}

/// The root navigator's observer, held here rather than built in `app.dart`'s
/// `build`.
///
/// `MaterialApp` is rebuilt whenever the accent or the ground changes, and a
/// fresh observer on each of those rebuilds would deregister and re-register
/// against the same `Navigator` every time a record changed colour. One
/// instance for the one root navigator sidesteps that: the list around it is
/// new each build, which `Navigator` handles, but the observer inside it is
/// the same object.
final ChromeRouteObserver rootChromeObserver = ChromeRouteObserver();
