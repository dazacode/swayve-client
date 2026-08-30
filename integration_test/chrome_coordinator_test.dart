// Exercises the real `dev.seanmusic.music_sync/chrome` channel end to end --
// `ChromeBridge` on a real engine talking to a real `ChromeCoordinator` in
// `ios/Runner/ChromeCoordinator.swift` -- rather than asserting on Dart-side
// state alone. A widget test can fake the platform channel and would pass
// even if native never actually applied anything; this test only passes if
// native's own `debugCurrentState` echoes back what was actually set, the
// same "don't trust the call succeeded, ask what was applied" principle
// `ChromeCoordinator`'s own doc comment describes -- and the same lesson this
// project already learned the hard way once from a real device crash that
// code review alone did not catch. See `app_launch_test.dart`'s own doc
// comment for why this has to be an integration test at all.
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:music_sync/core/native/chrome_bridge.dart';
import 'package:music_sync/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native chrome recedes and restores with presentation state', (
    tester,
  ) async {
    await app.main(const []);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pumpAndSettle(const Duration(seconds: 5));

    // Below iOS 26, and on every non-Apple platform, there is no chrome
    // coordinator and no channel registered for it -- `debugCurrentState`
    // reads that as null, the same "feature not present" answer
    // `ChromeBridge`'s own doc comment describes for every other
    // native-optional call in this app. This test only has anything to
    // prove on the platform the feature actually exists on.
    final initial = await ChromeBridge.debugCurrentState();
    if (initial == null) return;

    expect(initial, 'normal');

    // Entries are keyed by whatever put them on screen -- a `Route`, in the
    // app itself; a plain token here, since this test is exercising the
    // channel rather than the navigator. See `ChromeBridge._entries`.
    final player = Object();
    final queue = Object();
    final filters = Object();
    final album = Object();

    // The channel call is fire-and-forget from `ChromeBridge`'s own side --
    // give native's `UIView.animate` a moment to actually run before asking
    // what it applied.
    ChromeBridge.enter(player, ChromePresentationKind.immersive);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugCurrentState(), 'hidden');

    // A nested popover -- the queue sheet opening over Now Playing, say --
    // must not loosen the state back to `recede`: whichever entry is stricter
    // stays in force. See `ChromeBridge`'s own doc comment.
    ChromeBridge.enter(queue, ChromePresentationKind.popover);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugCurrentState(), 'hidden');

    ChromeBridge.leave(queue);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugCurrentState(), 'hidden');

    ChromeBridge.leave(player);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugCurrentState(), 'normal');

    // A standalone popover -- the plugin picker, a filter sheet -- recedes
    // rather than hiding outright, per `ChromePresentationKind.popover`'s
    // own doc comment.
    ChromeBridge.enter(filters, ChromePresentationKind.popover);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugCurrentState(), 'recede');

    ChromeBridge.leave(filters);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugCurrentState(), 'normal');

    // The minimize axis, and the case it exists for. An album page takes the
    // tab bar row away; an action sheet opened *on* that page has to dim what
    // is left without bringing the bar back. A single strictness ladder
    // covering both could not express that -- see
    // `ChromePresentationKind.focused`.
    expect(await ChromeBridge.debugMinimized(), false);

    ChromeBridge.enter(album, ChromePresentationKind.focused);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugMinimized(), true);
    expect(await ChromeBridge.debugCurrentState(), 'normal');

    ChromeBridge.enter(filters, ChromePresentationKind.popover);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugCurrentState(), 'recede');
    expect(await ChromeBridge.debugMinimized(), true);

    ChromeBridge.leave(filters);
    ChromeBridge.leave(album);
    await tester.pump(const Duration(milliseconds: 400));
    expect(await ChromeBridge.debugCurrentState(), 'normal');
    expect(await ChromeBridge.debugMinimized(), false);
  });
}
