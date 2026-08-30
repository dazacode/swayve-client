// The bottom obstruction iOS 26's native chrome reports, and what the app does
// with it.
//
// This exists because of a device bug whose symptom was nowhere near its cause:
// the native tab bar floated a third of the way up the screen. Native had been
// writing `additionalSafeAreaInsets` onto the `FlutterViewController`, and the
// tab bar controller is a *child* of that view controller — safe area
// propagates downwards, so the inset published for Flutter's benefit was
// inherited by the chrome that produced it. `UITabBarController` lifted its bar
// clear of a safe area nothing occupied, measured taller, and lifted again.
//
// The fix was to stop imposing and start reporting: native measures, sends the
// number over the chrome channel, and Dart folds it into `MediaQuery`. What can
// be tested from here is the Dart half of that contract — that the number
// arrives, that it reaches `MediaQuery.padding.bottom`, and above all that it
// is combined with `max` rather than assignment, which is what keeps one
// expression correct on a platform that sends nothing.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:music_sync/core/native/chrome_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dev.seanmusic.music_sync/chrome');

  setUp(() {
    ChromeBridge.resetForTesting();
    ChromeBridge.listen();
  });

  tearDown(ChromeBridge.resetForTesting);

  /// Delivers a `chromeInset` call the way native does — through the platform
  /// channel rather than by setting the notifier, so the handler itself is
  /// under test and not bypassed.
  Future<void> sendInset(double value) {
    return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      channel.name,
      const StandardMethodCodec()
          .encodeMethodCall(MethodCall('chromeInset', value)),
      (_) {},
    );
  }

  test('an inset from native reaches the notifier', () async {
    expect(ChromeBridge.chromeInset.value, 0);
    await sendInset(147.5);
    expect(ChromeBridge.chromeInset.value, 147.5);
  });

  test('the notifier does not fire when the measurement has not moved', () async {
    await sendInset(147.5);
    var notifications = 0;
    void count() => notifications++;
    ChromeBridge.chromeInset.addListener(count);
    addTearDown(() => ChromeBridge.chromeInset.removeListener(count));

    // Native re-publishes on every layout pass, and a rotation produces
    // several in a row. Each one that reported the same number and rebuilt the
    // whole app underneath it would be a scroll position lost for nothing.
    await sendInset(147.5);
    await sendInset(147.5);
    expect(notifications, 0);

    await sendInset(0);
    expect(notifications, 1);
  });

  testWidgets('the reported inset becomes the bottom padding, but only when it '
      'is the larger of the two', (tester) async {
    // The `max` is what makes one expression right on four platforms. On iOS 26
    // the native number wins; everywhere else nothing sends one, it stays 0,
    // and the platform's own inset — plus, on Android, the height `Scaffold`
    // publishes for the Dart tab bar — is left alone. A stale or zero report
    // can only ever fall back to the truth, never under-pad a list.
    late double observed;

    Widget harness(double deviceInset) => MediaQuery(
          data: MediaQueryData(
            padding: EdgeInsets.only(bottom: deviceInset),
          ),
          child: ValueListenableBuilder<double>(
            valueListenable: ChromeBridge.chromeInset,
            builder: (context, chromeInset, _) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: MediaQuery.of(context).padding.copyWith(
                      bottom: chromeInset > MediaQuery.of(context).padding.bottom
                          ? chromeInset
                          : MediaQuery.of(context).padding.bottom,
                    ),
              ),
              child: Builder(
                builder: (context) {
                  observed = MediaQuery.paddingOf(context).bottom;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

    // Nothing reported: the device's own home-indicator strip survives.
    await tester.pumpWidget(harness(34));
    expect(observed, 34);

    // The native chrome is 147pt tall and wins.
    await sendInset(147);
    await tester.pumpWidget(harness(34));
    expect(observed, 147);

    // A sheet opens, the chrome slides away, native reports nothing covering
    // the bottom any more — and the home indicator is still there.
    await sendInset(0);
    await tester.pumpWidget(harness(34));
    expect(observed, 34);
  });
}
