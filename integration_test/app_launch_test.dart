// Boots the real app exactly as a person launching it would, on a real
// engine (simulator or device) rather than the widget-test harness — the
// widget-test harness fakes platform channels and cannot reach anything in
// `ios/Runner/SceneDelegate.swift`, `NativeTabBarBridge`, or
// `NativePlayerStateBridge`, which is exactly the code under suspicion for a
// real-device launch crash. If a native crash or an unrecoverable Dart error
// takes the process down during startup, this test loses its connection to
// the app and fails loudly, with whatever the platform's own console
// printed still visible in the CI job's log — including native crash
// output the driving machine has no Mac to read directly.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:music_sync/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('app launches without crashing', (tester) async {
    await app.main(const []);

    // Several pumps rather than one `pumpAndSettle`: the real startup path
    // runs async work (`AppPaths.init`, `Log.attachFile`, `DeviceIdentity.load`,
    // ...) before its first `runApp`, and `pumpAndSettle` only drives frames
    // that are already scheduled — it has nothing to wait on until `runApp`
    // has actually happened at least once.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpAndSettle(const Duration(seconds: 5));

    // If the process is still alive and pumping frames five seconds in, the
    // one thing this test exists to prove is already true: it didn't crash
    // on launch. Not asserting on any particular screen's content — this is
    // a survival check, not a UI test, and the real app's very first screen
    // legitimately differs between a fresh install (onboarding) and a
    // returning one (the shell).
    expect(tester.binding.rootElement, isNotNull);
  });
}
