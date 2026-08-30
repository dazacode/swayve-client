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

import 'package:music_sync/core/diagnostics/log.dart';
import 'package:music_sync/core/diagnostics/log_event.dart';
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

    _expectNoFatalEvents();
  });
}

/// Fails the run if anything reached [LogLevel.fatal] during startup.
///
/// ## Why survival is not the whole gate
///
/// The check above, and the CI job's own crash gate around it, both ask the
/// same question: is the process still there. That question has a blind spot
/// the width of the bug that prompted this. `CrashReporter` installs
/// [FlutterError.onError] and `PlatformDispatcher.onError`, and both of those
/// exist precisely so that an error *does not* take the process down — a
/// `Null check operator used on a null value` raised inside a `State.dispose`
/// is caught by the framework, reported, and the app carries on pumping
/// frames. Nothing aborts, so no `SIGABRT` and no
/// `NSInternalInconsistencyException` reaches the simulator's console, and the
/// job's `grep` for fatal signatures finds nothing to complain about.
///
/// So the app is shipped with a `FATAL` in its own diagnostics that every
/// automated gate agreed was fine. That is exactly how the current one got as
/// far as a physical device.
///
/// This closes it from the inside. Every one of those handlers routes through
/// [CrashReporter] and therefore through [Log.fatal], so the app's own count
/// of fatal events is the one number that knows. Zero is the only acceptable
/// answer, and the assertion prints the offending lines *with their stacks*,
/// which on a CI runner is the difference between "something went wrong on
/// launch" and a file and a line number.
void _expectNoFatalEvents() {
  final fatals = Log.recent(minimum: LogLevel.fatal, limit: 20);
  if (fatals.isEmpty) return;

  // `lineWithStack` rather than `line`: a fatal is the one level where the
  // stack is the whole point, and this is the only place it can be read from
  // a machine nobody has a debugger attached to.
  final report = fatals.map((event) => event.lineWithStack).join('\n\n');
  fail(
    'Launch produced ${fatals.length} FATAL event(s); expected none.\n\n'
    '$report',
  );
}
