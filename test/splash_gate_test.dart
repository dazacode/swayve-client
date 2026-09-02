import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/splash.dart';

/// Guards on when the splash leaves.
///
/// The animation itself is a matter of taste and is not defended here. What is
/// defended is the contract around it, because every one of these has a failure
/// mode that ships silently and is miserable to diagnose from a bug report: a
/// logo that never goes away, a logo that goes away and leaves an invisible
/// sheet swallowing the first tap, a logo that waits forever on a sync that is
/// never going to finish, and a launch animation that plays in full for
/// somebody who has asked their phone for less movement.
void main() {
  /// The splash over something that counts taps, which is how "has it really
  /// gone" is asked here. Looking for the overlay widget would prove it was
  /// removed from the tree; tapping through proves the thing that actually
  /// matters, which is that the app underneath is reachable again.
  Widget host({
    required bool ready,
    required VoidCallback onTap,
    bool calm = false,
  }) {
    return MediaQuery(
      data: MediaQueryData(size: const Size(400, 800), disableAnimations: calm),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: SplashGate(
          ready: ready,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }

  /// Puts the splash up and lets its animation start counting.
  ///
  /// The second pump is not decoration. `pumpWidget` renders the frame the gate
  /// is built in, and a ticker started during a build does not receive its
  /// first tick until the frame after — so without this every duration below
  /// would be measured from a clock that had not started.
  Future<void> launch(WidgetTester tester, Widget app) async {
    await tester.pumpWidget(app);
    await tester.pump();
  }

  /// Runs the splash out and waits for the tree to stop moving.
  ///
  /// `pumpAndSettle` rather than a counted sequence of pumps: the exit is begun
  /// from a callback at the end of a frame, so it does not start counting until
  /// the frame after that, and the removal lands a frame after *that*. Spelling
  /// those out by hand is arithmetic that has to be redone every time a
  /// duration changes. It is only safe here because nothing is repeating — the
  /// one animation in this widget that loops is the hold, and every call below
  /// happens after something has told the hold to stop.
  Future<void> settle(WidgetTester tester) => tester.pumpAndSettle();

  testWidgets(
    'covers the app while it assembles, and lets go when both are done',
    (tester) async {
      var taps = 0;
      await launch(tester, host(ready: true, onTap: () => taps++));

      // Mid-animation: the child is built and laid out — that is the whole point
      // of a gate rather than a screen — but nothing reaches it.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byType(SizedBox), warnIfMissed: false);
      expect(taps, 0);

      // Out the far end of the intro, then out through the dissolve.
      await settle(tester);

      await tester.tap(find.byType(SizedBox));
      expect(taps, 1);
    },
  );

  testWidgets('waits for startup rather than leaving on time', (tester) async {
    var taps = 0;
    await launch(tester, host(ready: false, onTap: () => taps++));

    // Well past the animation, and still up: the app has not said it is ready.
    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byType(SizedBox), warnIfMissed: false);
    expect(taps, 0);

    await tester.pumpWidget(host(ready: true, onTap: () => taps++));
    await settle(tester);

    await tester.tap(find.byType(SizedBox));
    expect(taps, 1);

    // The breath it takes while holding is a repeating animation, and a
    // repeating animation still running at the end of a test is a widget that
    // would still be running in the app.
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('gives up waiting rather than holding the app hostage', (
    tester,
  ) async {
    var taps = 0;
    // Never becomes ready — a first-run sync against a computer that is not
    // there, which is exactly the case the ceiling exists for.
    await launch(tester, host(ready: false, onTap: () => taps++));

    await tester.pump(const Duration(seconds: 4));
    await settle(tester);

    await tester.tap(find.byType(SizedBox));
    expect(taps, 1);
  });

  testWidgets('honours reduce motion by being brief rather than by being fast', (
    tester,
  ) async {
    var taps = 0;
    await launch(tester, host(ready: true, onTap: () => taps++, calm: true));
    final started = tester.binding.clock.now();

    // No travel at all: a moment of the finished mark, then the app. Anything
    // approaching the full 1.6 seconds here would mean the animation was merely
    // sped up, which is not what the setting asks for.
    await settle(tester);
    // Nothing here waited out a 1.6-second animation: with movement switched
    // off the intro has no duration at all, and `pumpAndSettle` above returned
    // as soon as the short dissolve did.
    expect(
      tester.binding.clock.now().difference(started).inMilliseconds,
      lessThan(600),
    );

    await tester.tap(find.byType(SizedBox));
    expect(taps, 1);
  });
}
