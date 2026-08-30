// The route -> native-chrome policy, on the platform channel rather than on
// Dart-side bookkeeping.
//
// `integration_test/chrome_coordinator_test.dart` proves the other half — that
// native actually applies what it is sent — but it can only do that on iOS 26,
// and returns early everywhere else. So on every machine this project is
// developed and CI'd on, that test asserts nothing at all. This one covers
// what a mock channel can honestly cover: that pushing a route produces the
// right call, and, more to the point, that pushing an *ordinary* route
// produces none.
//
// The failure this exists to catch is silent by nature. A sheet added
// somewhere in the app that native is never told about does not throw, does
// not fail a build, and does not fail any other test — it just leaves a fully
// lit tab bar sitting on top of the sheet on somebody's phone. That is exactly
// how `showAdaptiveConfirm` and `showAdaptivePrompt` went unwired for as long
// as they did.
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoModalPopupRoute;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:music_sync/app/shell/chrome_policy.dart';
import 'package:music_sync/core/native/chrome_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dev.seanmusic.music_sync/chrome');
  late List<MethodCall> calls;

  setUp(() {
    calls = <MethodCall>[];
    ChromeBridge.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    ChromeBridge.resetForTesting();
  });

  /// The visibility state native was told about most recently, or null if it
  /// was never told anything.
  String? lastState() {
    for (final call in calls.reversed) {
      if (call.method == 'setVisibility') {
        return (call.arguments as Map)['state'] as String?;
      }
    }
    return null;
  }

  /// As [lastState], for the independent minimize axis.
  bool? lastMinimized() {
    for (final call in calls.reversed) {
      if (call.method == 'setTabBarMinimized') return call.arguments as bool?;
    }
    return null;
  }

  /// A navigator carrying the observer, plus a handle on it. The home route is
  /// an ordinary page, which is itself part of what the first test asserts.
  Future<NavigatorState> pumpShell(WidgetTester tester) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: key,
        navigatorObservers: [ChromeRouteObserver()],
        home: const SizedBox.shrink(),
      ),
    );
    return key.currentState!;
  }

  testWidgets('an ordinary page push leaves the chrome alone', (tester) async {
    final navigator = await pumpShell(tester);

    // The default, and the common one: Albums, Libraries, every Settings leaf
    // and every editor go through here. Apple's own apps do not take the tab
    // bar away because somebody tapped into a list, and neither does this.
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink()),
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, isEmpty);
  });

  testWidgets('a bottom sheet hides the chrome rather than dimming it', (
    tester,
  ) async {
    final navigator = await pumpShell(tester);

    // The Filters regression, and the reason `kindOf` distinguishes two kinds
    // of `PopupRoute`. This sheet rises from the same edge the tab bar is
    // anchored to, so a bar dimmed to 55% is still a bar sitting on top of the
    // sheet's bottom row of controls — which is exactly what a device
    // screenshot showed.
    unawaited(
      navigator.push(
        ModalBottomSheetRoute<void>(
          builder: (_) => const SizedBox.shrink(),
          isScrollControlled: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastState(), 'hidden');

    navigator.pop();
    await tester.pumpAndSettle();
    expect(lastState(), 'normal');
  });

  testWidgets('a Cupertino modal popup hides the chrome too', (tester) async {
    final navigator = await pumpShell(tester);

    // `showAdaptiveMenu`, `showQueueSheet` and the filter sheet all present
    // through this on Apple platforms.
    unawaited(
      navigator.push(
        CupertinoModalPopupRoute<void>(
          builder: (_) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastState(), 'hidden');

    navigator.pop();
    await tester.pumpAndSettle();
    expect(lastState(), 'normal');
  });

  testWidgets('a dialog recedes the chrome and restores it', (tester) async {
    final navigator = await pumpShell(tester);

    // Nothing tags this. It is classified by being a `PopupRoute`, which is
    // what every modal helper in Flutter produces — `showDialog`,
    // `showModalBottomSheet`, `showCupertinoModalPopup`, `showMenu` — and is
    // how the alerts and prompts that were never hand-wired get covered.
    unawaited(
      navigator.push(
        DialogRoute<void>(
          context: navigator.context,
          builder: (_) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastState(), 'recede');

    navigator.pop();
    await tester.pumpAndSettle();
    expect(lastState(), 'normal');
  });

  testWidgets('a tagged sheet hides the chrome outright', (tester) async {
    final navigator = await pumpShell(tester);

    unawaited(
      navigator.push(
        ChromePolicy.tag(
          MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink()),
          ChromePresentationKind.sheet,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastState(), 'hidden');

    navigator.pop();
    await tester.pumpAndSettle();
    expect(lastState(), 'normal');
  });

  testWidgets('a focused page minimizes without hiding, and composes with a '
      'popover', (tester) async {
    final navigator = await pumpShell(tester);

    // The album/artist case. The tab bar row goes; the mini-player accessory
    // stays, which is the whole reason this is a separate axis rather than a
    // fourth rung of the visibility ladder.
    unawaited(
      navigator.push(
        ChromePolicy.tag(
          MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink()),
          ChromePresentationKind.focused,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastMinimized(), isTrue);
    expect(lastState(), anyOf(isNull, 'normal'));

    // And the case the two axes exist for: an action sheet opened *on* an
    // album page dims what is left without bringing the bar back. A single
    // ordering over all four kinds gets one of these two wrong whichever way
    // it falls.
    unawaited(
      navigator.push(
        DialogRoute<void>(
          context: navigator.context,
          builder: (_) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastState(), 'recede');
    expect(lastMinimized(), isTrue);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(lastState(), 'normal');
    expect(lastMinimized(), isTrue);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(lastMinimized(), isFalse);
  });

  testWidgets('a route removed rather than popped still releases the chrome', (
    tester,
  ) async {
    final navigator = await pumpShell(tester);

    // `popUntil` — which is what tapping an already-selected tab does to
    // return it to its root — removes routes without popping them. Missing
    // `didRemove` is how the chrome ends up stuck hidden on a screen that is
    // no longer showing.
    unawaited(
      navigator.push(
        ChromePolicy.tag(
          MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink()),
          ChromePresentationKind.sheet,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastState(), 'hidden');

    navigator.popUntil((route) => route.isFirst);
    await tester.pumpAndSettle();
    expect(lastState(), 'normal');
  });

  testWidgets('the chrome is held off until a tab shell mounts', (
    tester,
  ) async {
    // Native builds the tab bar during `willConnectTo`, long before Dart has
    // decided what to show — so without this the bar is up and fully lit over
    // the launch animation and the introduction, both of which are
    // full-screen moments with nowhere to navigate to.
    ChromeBridge.holdForBoot();
    expect(lastState(), 'hidden');

    final shell = Object();
    ChromeBridge.shellMounted(shell);
    expect(lastState(), 'normal');

    ChromeBridge.shellDisposed(shell);
    expect(lastState(), 'hidden');
  });

  testWidgets('a superseded shell cannot take the bar back from its '
      'replacement', (tester) async {
    // Flutter builds a replacement shell's `initState` *before* running the
    // outgoing shell's `dispose`, and the mobile shell is confirmed to remount
    // once, moments after the introduction hands off to it. Unguarded, the
    // outgoing `dispose` re-hides the bar immediately after its replacement
    // released it, and it never comes back for the rest of the process.
    ChromeBridge.holdForBoot();
    final outgoing = Object();
    ChromeBridge.shellMounted(outgoing);

    final replacement = Object();
    ChromeBridge.shellMounted(replacement);
    ChromeBridge.shellDisposed(outgoing);

    expect(lastState(), 'normal');
  });

  testWidgets('the splash keeps the chrome away after the shell releases the '
      'boot hold', (tester) async {
    // The sequence that put a tab bar over the launch animation on a device.
    // `SplashGate` is an overlay *over* the shell, built at the same time so
    // the app can warm up behind it — so `MobileShell` mounts and quite
    // correctly reports that its four tabs exist, releasing the boot hold,
    // while the logo is still on screen. The splash holding an entry of its
    // own is what survives that.
    //
    // It cannot be solved by painting order: the native tab bar is a
    // `UITabBarController` drawn by UIKit above everything Flutter renders.
    final splash = Object();
    final shell = Object();

    ChromeBridge.holdForBoot();
    ChromeBridge.enter(splash, ChromePresentationKind.immersive);
    expect(lastState(), 'hidden');

    ChromeBridge.shellMounted(shell);
    expect(lastState(), 'hidden');

    ChromeBridge.leave(splash);
    expect(lastState(), 'normal');
  });

  testWidgets('entries are released by identity, not by arrival order', (
    tester,
  ) async {
    // Two navigators feed this in the real app — the root one and the tab the
    // page was pushed inside — and they do not unwind in step. A sheet
    // presented from the root can outlive a page pushed inside a tab after
    // it, so retiring "the last entry" would retire the wrong one and leave
    // the chrome in a state nothing on screen asked for.
    final page = Object();
    final sheet = Object();

    ChromeBridge.enter(page, ChromePresentationKind.focused);
    ChromeBridge.enter(sheet, ChromePresentationKind.sheet);
    expect(lastState(), 'hidden');

    ChromeBridge.leave(page);
    expect(lastMinimized(), isFalse);
    expect(lastState(), 'hidden');

    ChromeBridge.leave(sheet);
    expect(lastState(), 'normal');
  });
}
