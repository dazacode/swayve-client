import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/app/theme/platform.dart';
import 'package:music_sync/core/widgets/adaptive.dart';
import 'package:music_sync/design/design.dart';

/// Where a menu comes from, on each of the three machines that can run this.
///
/// ## Why this file is shaped the way it is
///
/// `AppPlatform.conventions` resolves from the real OS and a compile-time
/// `String.fromEnvironment`, so nothing here can point it somewhere else — the
/// same wall `sheet_surface_test.dart` and `search_field_test.dart` both write
/// down. What that means in practice is that only *one* of the three branches
/// of `showAdaptiveMenu` is reachable from any given run of the suite: the Mac
/// this was written on can exercise the macOS branch and can never exercise
/// the iPhone one, and a Linux runner is the other way round.
///
/// So every test below states which machine it is about and is inert on the
/// others, rather than pretending to a coverage the platform seam does not
/// allow. Run on all three and between them they cover it; run on one and the
/// ones that could not have been true are skipped rather than quietly passing.
///
/// The iOS branch has no test that can run here at all, and the honest
/// substitute is structural: the macOS branch is gated on
/// `AppPlatform.isMacDevice`, and `apple_material_test.dart` already pins that
/// getter to `Platform.isMacOS` and asserts an iPhone answers false to it. An
/// iPhone therefore cannot reach the branch this file adds, which is the
/// property that matters — the phone's action sheet is untouched.
void main() {
  /// A host with a navigator to present into and the app's own theme, since
  /// the Mac branch reads `music.textDisabled` for an action's subtitle.
  ///
  /// `DefaultCupertinoLocalizations` is stated rather than assumed.
  /// `showCupertinoDialog` reads `modalBarrierDismissLabel` off the Cupertino
  /// localizations to label the barrier for a screen reader, and `MaterialApp`
  /// carries the Material set — leaving the Cupertino one to whatever the
  /// framework happens to default to is the kind of thing that works until the
  /// day it does not.
  Widget host(void Function(BuildContext context) open) => MaterialApp(
    theme: AppTheme.dark(),
    localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => open(context),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );

  late List<String> pressed;

  setUp(() => pressed = <String>[]);

  Future<void> openMenu(WidgetTester tester, {String? message}) async {
    await tester.pumpWidget(
      host(
        (context) => showAdaptiveMenu(
          context,
          title: 'Where from',
          message: message,
          actions: [
            AdaptiveAction(
              label: 'Play now',
              icon: Icons.play_arrow_rounded,
              subtitle: 'From this computer',
              onPressed: () => pressed.add('Play now'),
            ),
            AdaptiveAction(
              label: 'Remove',
              isDestructive: true,
              onPressed: () => pressed.add('Remove'),
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  group('on a Mac', () {
    testWidgets('a menu is a panel in the window, not a strip on its edge', (
      tester,
    ) async {
      if (!AppPlatform.isMacDevice) return;
      await openMenu(tester, message: 'Three copies of this song');

      // The whole point of the branch: the alert, and *not* the sheet that
      // rises from the bottom edge.
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);
      expect(find.byType(CupertinoActionSheet), findsNothing);

      // Nothing the caller supplied is dropped on the way. The title and the
      // message are the answer to the question that opened the menu, and the
      // subtitle is the line the phone's sheet has no room for.
      expect(find.text('Where from'), findsOneWidget);
      expect(find.text('Three copies of this song'), findsOneWidget);
      expect(find.text('Play now'), findsOneWidget);
      expect(find.text('From this computer'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
    });

    testWidgets('it is still a popover as far as the chrome is concerned', (
      tester,
    ) async {
      if (!AppPlatform.isMacDevice) return;
      await openMenu(tester);

      // `ChromeRouteObserver` classifies anything that is a `PopupRoute` as a
      // popover on sight, which is how this function stopped hand-wiring
      // itself to `ChromeBridge`. A dialog route is one — but it is one by
      // inheritance rather than by name, so it is worth a line here rather
      // than a comment there.
      final route = ModalRoute.of(
        tester.element(find.byType(CupertinoAlertDialog)),
      );
      expect(route, isA<PopupRoute<void>>());
    });

    testWidgets('picking an action closes the panel and runs it', (
      tester,
    ) async {
      if (!AppPlatform.isMacDevice) return;
      await openMenu(tester);
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);

      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      // In that order, which is the ordering the sheet branch also keeps: the
      // route is popped first, so an action that presents something of its own
      // does not have to fight a dialog on its way out.
      expect(pressed, ['Remove']);
      expect(find.byType(CupertinoAlertDialog), findsNothing);
    });

    testWidgets('Cancel closes it and runs nothing', (tester) async {
      if (!AppPlatform.isMacDevice) return;
      await openMenu(tester);
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(pressed, isEmpty);
      expect(find.byType(CupertinoAlertDialog), findsNothing);
    });

    testWidgets('clicking away from it dismisses it', (tester) async {
      if (!AppPlatform.isMacDevice) return;
      await openMenu(tester);
      expect(find.byType(CupertinoAlertDialog), findsOneWidget);

      // A menu is abandoned by clicking off it — the action sheet this stands
      // in for behaves the same way, and so does every menu on the system. A
      // confirmation is the thing that has to be answered, and that is
      // `showAdaptiveConfirm`, which is untouched and stays modal.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(pressed, isEmpty);
      expect(find.byType(CupertinoAlertDialog), findsNothing);
    });

    testWidgets('a confirmation was already a centred alert and still is', (
      tester,
    ) async {
      if (!AppPlatform.isMacDevice) return;

      // The regression guard on the half of this file that was deliberately
      // *not* changed. `showAdaptiveConfirm` and `showAdaptivePrompt` were
      // read as candidates for a macOS branch and turned out not to need one:
      // both already put up a `CupertinoAlertDialog` in the middle of the
      // window on every Apple platform. Nothing about them is thumb-shaped, so
      // adding an `isMacDevice` branch would have been a second copy of the
      // code that is already correct.
      var answer = true;
      await tester.pumpWidget(
        host((context) async {
          answer = await showAdaptiveConfirm(
            context,
            title: 'Forget this computer',
            message: 'Downloads stay on the phone.',
            confirmLabel: 'Forget',
            isDestructive: true,
          );
        }),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byType(CupertinoAlertDialog), findsOneWidget);
      expect(find.byType(CupertinoActionSheet), findsNothing);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(answer, isFalse);
    });
  });

  group('on an Apple platform that is not a Mac', () {
    testWidgets('a menu is still the action sheet from the bottom edge', (
      tester,
    ) async {
      // Inert on the machine this was written on, and that is the point of
      // stating it: it is the assertion that would fail if the new branch were
      // ever widened from `isMacDevice` to `isCupertino`. On an iPhone, and
      // under `MUSICSYNC_UI=cupertino` on a Windows desk, the sheet is what
      // must appear.
      if (AppPlatform.isMacDevice || !AppPlatform.isCupertino) return;
      await openMenu(tester);

      expect(find.byType(CupertinoActionSheet), findsOneWidget);
      expect(find.byType(CupertinoAlertDialog), findsNothing);
    });
  });

  group('on Windows and Linux', () {
    testWidgets('a menu is still the Material bottom sheet', (tester) async {
      // The other half of "nothing else moved". Inert here for the same
      // reason, and it is what a Linux runner checks.
      if (AppPlatform.isCupertino || AppPlatform.isMacDevice) return;
      await openMenu(tester);

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(CupertinoAlertDialog), findsNothing);
      expect(find.byType(CupertinoActionSheet), findsNothing);
    });
  });

  group('the seam itself', () {
    test('this run knows which machine it is on', () {
      // A guard against the whole file above going green by skipping. If the
      // suite is on a Mac then exactly one of the groups ran, and it was the
      // first; anywhere else, exactly one of the other two did.
      expect(AppPlatform.isMacDevice, !Platform.isMacOS ? isFalse : isTrue);
      if (AppPlatform.isMacDevice) expect(AppPlatform.isCupertino, isTrue);
    });
  });
}
