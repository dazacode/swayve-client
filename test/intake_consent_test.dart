import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/intake.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/setup/intake_consent_view.dart';

/// The screen that asks permission to touch somebody else's files.
///
/// Everything here is about the two ways this screen can do real harm:
/// recommending a copy onto a drive that cannot hold it, and letting somebody
/// walk past the question without answering it. Both are quiet failures — the
/// first only shows up when the disk fills, and the second only when files
/// have already moved.
const _gb = 1024 * 1024 * 1024;

IntakeFacts facts({
  int songs = 4312,
  int bytes = 41 * _gb,
  int? free = 300 * _gb,
  int sameVolume = 41 * _gb,
  int alreadyKnown = 0,
  bool writable = true,
  String destination = r'D:\Swayve',
}) =>
    IntakeFacts(
      songs: songs,
      bytes: bytes,
      destination: destination,
      freeBytesAtDestination: free,
      bytesOnSameVolume: sameVolume,
      alreadyKnown: alreadyKnown,
      destinationWritable: writable,
    );

void main() {
  group('what the numbers say', () {
    test('a copy that fits comfortably is the recommendation', () {
      // Copy is the reversible one: every original stays put, so a person who
      // regrets it has lost nothing but disk.
      expect(facts().recommended, IntakeMode.copy);
      expect(facts().copyFits, isTrue);
    });

    test('a copy with no room is not recommended and not offered', () {
      final tight = facts(bytes: 41 * _gb, free: 20 * _gb);
      expect(tight.copyFits, isFalse);
      expect(tight.recommended, IntakeMode.move);
    });

    test('a copy that only just fits counts as not fitting', () {
      // Filling a Windows system drive to the last byte breaks things that
      // outlive this app, so the margin is deliberate rather than decorative.
      final justOver = facts(bytes: 41 * _gb, free: 42 * _gb);
      expect(justOver.copyFits, isFalse,
          reason: 'one spare gigabyte is not room');

      final clear = facts(bytes: 41 * _gb, free: 44 * _gb);
      expect(clear.copyFits, isTrue);
    });

    test('a move entirely within one drive is instant', () {
      expect(facts(bytes: 41 * _gb, sameVolume: 41 * _gb).moveIsInstant, isTrue);
      expect(
        facts(bytes: 41 * _gb, sameVolume: 20 * _gb).moveIsInstant,
        isFalse,
      );
    });

    test('free space that could not be measured does not veto copying', () {
      // `fsutil` is not on every Windows edition and policy can block it.
      // Reading that silence as "no room" would hide the reversible option
      // and steer somebody into moving their only copies over a missing
      // diagnostic.
      final unknown = facts(free: null);
      expect(unknown.freeSpaceKnown, isFalse);
      expect(unknown.copyFits, isTrue);
      expect(unknown.recommended, IntakeMode.copy);
    });

    test('a destination that cannot be written to blocks both options', () {
      // A disconnected drive or a read-only share is not fixed by choosing
      // the other option — both write to the same place.
      final stuck = facts(writable: false);
      expect(stuck.copyFits, isFalse);
      expect(stuck.moveIsPossible, isFalse);
    });

    test('an empty selection is not instant, it is nothing', () {
      // Guards the degenerate case where 0 == 0 would otherwise read as "every
      // byte is already in place" and promise an instant move of no files.
      expect(facts(bytes: 0, sameVolume: 0).moveIsInstant, isFalse);
      expect(facts(bytes: 0, sameVolume: 0).sameVolumeFraction, 0);
    });
  });

  group('the screen', () {
    Widget host(Widget child) => MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: child,
            ),
          ),
        );

    /// Lays the page out tall enough to exist in one piece.
    ///
    /// The view scrolls in real use, and the default 800x600 test surface cuts
    /// it off just below the headline — which would leave every assertion
    /// below looking at a page whose two options had never been built. The
    /// surface has to be resized rather than wrapped in a `MediaQuery`: the
    /// wrapper changes what widgets are *told*, while the viewport that
    /// decides what a `ListView` bothers to build comes from the real one.
    Future<void> pump(WidgetTester tester, Widget child) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host(child));
    }

    Widget view(
      IntakeFacts data, {
      IntakeMode? mode,
      ValueChanged<IntakeMode>? onModeChanged,
      VoidCallback? onConfirm,
    }) =>
        IntakeConsentView(
          facts: data,
          mode: mode,
          onModeChanged: onModeChanged ?? (_) {},
          onChangeDestination: () {},
          onConfirm: onConfirm,
          onBack: () {},
        );

    testWidgets('nothing is chosen for you', (tester) async {
      await pump(tester, (view(facts())));

      // A pre-selected radio button is an answer the app gave on somebody's
      // behalf, on the one screen where that is not acceptable.
      expect(find.text('Choose one'), findsOneWidget);
      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(button.onPressed, isNull);
    });

    testWidgets('confirming names the act and the amount', (tester) async {
      await pump(
        tester,
        view(facts(songs: 4312), mode: IntakeMode.move, onConfirm: () {}),
      );

      // Not "Continue". The button says what is about to happen to how many
      // files, because this is the last moment anybody can change their mind.
      expect(find.text('Move 4312 songs'), findsOneWidget);
    });

    testWidgets('an instant move says so', (tester) async {
      await pump(tester, view(facts(bytes: 41 * _gb, sameVolume: 41 * _gb)));

      expect(
        find.textContaining('instant', findRichText: true),
        findsWidgets,
      );
    });

    testWidgets('a split across drives reports the honest fraction',
        (tester) async {
      await pump(tester, view(facts(bytes: 100 * _gb, sameVolume: 60 * _gb)));

      // Somebody with music on two drives should know half of this is a
      // rename and half is a transfer, because that is the difference between
      // waiting and not.
      expect(find.textContaining('60%'), findsOneWidget);
    });

    testWidgets('a copy that will not fit is disabled and says why',
        (tester) async {
      var chosen = 0;
      await pump(
        tester,
        view(
          facts(bytes: 41 * _gb, free: 20 * _gb),
          onModeChanged: (_) => chosen++,
        ),
      );

      // `StatusLabel` sets its own case — these read as utility labels.
      expect(find.text('NOT ENOUGH ROOM'), findsOneWidget);
      expect(find.textContaining('Choose somewhere with more space'),
          findsOneWidget);

      await tester.tap(find.text('Leave your files where they are'));
      await tester.pump();
      expect(chosen, 0, reason: 'the impossible option must not be selectable');
    });

    testWidgets('undo is promised only where it is real', (tester) async {
      await pump(tester, view(facts(), mode: IntakeMode.move));
      expect(find.textContaining('Undo puts everything back'), findsOneWidget);

      // A copy's originals never left, so there is nothing to put back and
      // claiming otherwise would be a promise the app cannot keep.
      await pump(tester, (view(facts(), mode: IntakeMode.copy)));
      await tester.pump();
      expect(find.textContaining('Undo puts everything back'), findsNothing);
    });

    testWidgets('an unwritable destination says so and offers nothing',
        (tester) async {
      var chosen = 0;
      await pump(
        tester,
        view(facts(writable: false), onModeChanged: (_) => chosen++),
      );

      expect(find.text("SWAYVE CAN'T WRITE HERE"), findsOneWidget);
      // Not "not enough room" — sending somebody off to clear disk space they
      // do not need is worse than saying nothing.
      expect(find.text('NOT ENOUGH ROOM'), findsNothing);
      expect(find.text("CAN'T WRITE THERE"), findsNWidgets(2));

      await tester.tap(find.text('Bring your files into Swayve'));
      await tester.pump();
      expect(chosen, 0);
    });

    testWidgets('unmeasurable free space is admitted, not invented',
        (tester) async {
      await pump(tester, view(facts(free: null)));

      expect(find.text("Couldn't check free space"), findsOneWidget);
      expect(find.textContaining('could not check how much there is'),
          findsOneWidget);
    });

    testWidgets('files already in the library are accounted for', (tester) async {
      await pump(tester, (view(facts(alreadyKnown: 214))));

      // A count that shrinks between two screens needs a reason attached, or
      // it reads as songs having gone missing.
      expect(find.textContaining('214 songs already in your library'),
          findsOneWidget);
    });
  });
}
