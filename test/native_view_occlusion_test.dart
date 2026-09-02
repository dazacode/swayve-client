// Now Playing's two native controls, and the question of whether they know
// something has been presented over them.
//
// ## What this test can and cannot honestly cover
//
// The bug it exists for is a *compositing* one: `MPVolumeView` and
// `AVRoutePickerView` reach the screen as `UiKitView`s, which the iOS embedder
// lifts out of the layer tree and inserts into UIKit's own view hierarchy. A
// `CupertinoActionSheet` raised over Now Playing was landing underneath the
// volume slider — its tinted track and white thumb drawn across the sheet's
// own rows.
//
// None of that is reproducible here and it is worth being plain about why,
// rather than leaving a future reader to conclude the coverage is thin.
// `flutter test` has no embedder and no UIKit: a `UiKitView` under the test
// binding renders nothing at all, and the widget tree's own paint order is
// always correct, so a test that pumped the screen and asserted "the action
// sheet's rows are hit-testable" would have passed cheerfully on every build
// that shipped the bug. There is no assertion available that fails before the
// fix and passes after it, because the failure is not in the tree.
//
// What *is* here, and is where the actual subtlety of the fix lives, is the
// mechanism [Frontmost] is built on: does a route being pushed above this one
// arrive at a widget deep inside it as a rebuild, unprompted? If it does not,
// the wrapper is inert and the native view stays mounted with a sheet over it
// — the exact bug, with the fix apparently in place. That is answerable
// without an embedder, and it is what is asserted below.
import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoModalPopupRoute;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:music_sync/core/widgets/adaptive.dart';

void main() {
  /// Pumps one widget inside a route and records what [Frontmost.isCovered]
  /// answered on every build of it, so a flip can be told apart from a stale
  /// value that simply was never asked again.
  Future<GlobalKey<NavigatorState>> pumpUnderARoute(
    WidgetTester tester,
    List<bool> answers,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Builder(
          builder: (context) {
            answers.add(Frontmost.isCovered(context));
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return navigator;
  }

  testWidgets('a route with nothing over it reads as uncovered', (
    tester,
  ) async {
    final answers = <bool>[];
    await pumpUnderARoute(tester, answers);

    expect(answers, isNotEmpty);
    expect(answers.last, isFalse);
  });

  testWidgets(
    'an action sheet pushed over the route rebuilds what is under it',
    (tester) async {
      final answers = <bool>[];
      final navigator = await pumpUnderARoute(tester, answers);
      expect(answers.last, isFalse);
      final buildsBefore = answers.length;

      // The exact route `showAdaptiveMenu` produces on Apple platforms — see
      // `showCupertinoModalPopup`, which builds one of these and pushes it on
      // the *root* navigator by default. Pushed directly rather than through
      // the helper so this test is about the ordering question alone and does
      // not drag in an action sheet's own layout.
      unawaited(
        navigator.currentState!.push(
          CupertinoModalPopupRoute<void>(
            builder: (_) => const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Both halves matter. That the answer changed is the point; that it took
      // a rebuild to say so is what proves nothing else had to notice the push
      // and tell the page about it.
      expect(answers.length, greaterThan(buildsBefore));
      expect(answers.last, isTrue);
    },
  );

  testWidgets('dismissing it puts the page back on top', (tester) async {
    final answers = <bool>[];
    final navigator = await pumpUnderARoute(tester, answers);

    unawaited(
      navigator.currentState!.push(
        CupertinoModalPopupRoute<void>(builder: (_) => const SizedBox.shrink()),
      ),
    );
    await tester.pumpAndSettle();
    expect(answers.last, isTrue);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(answers.last, isFalse);
  });

  testWidgets('a widget with no route above it at all reads as uncovered', (
    tester,
  ) async {
    // A screen pumped bare, which is how most of this suite builds one. Null
    // there means "not in a navigator", and nothing can be presented over
    // something that was never presented.
    var covered = true;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(
          builder: (context) {
            covered = Frontmost.isCovered(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(covered, isFalse);
  });

  testWidgets('the wrapper itself is a pass-through off iOS', (tester) async {
    // Pinned deliberately. [Frontmost] swaps its child for a reserved box only
    // where there is a `UiKitView` to keep out of the way; making it
    // unconditional would take an 8pt gap out of the footer on Android and
    // Windows the moment a bottom sheet — which does *not* cover the whole
    // page there — came up. This suite only ever runs on a desktop host, so
    // `Platform.isIOS` is false and this is the branch under test.
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Frontmost(
          height: 32,
          child: Text('native', textDirection: TextDirection.ltr),
        ),
      ),
    );
    expect(find.text('native'), findsOneWidget);

    unawaited(
      navigator.currentState!.push(
        CupertinoModalPopupRoute<void>(builder: (_) => const SizedBox.shrink()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('native'), findsOneWidget);
  });
}
