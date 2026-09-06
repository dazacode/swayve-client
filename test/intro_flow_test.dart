import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/onboarding/intro_flow.dart';
import 'package:provider/provider.dart';

/// The first launch, and the two ways it can quietly fail.
///
/// The first is a nag: an introduction that is not written down the moment it
/// is left comes back tomorrow, and every path out of this flow is a different
/// chance to forget — skipping, choosing a source, or leaving with the system
/// back gesture. Each one is exercised here, because each one writes the flag
/// from a different place in the code.
///
/// The second is a dead end. The chooser offers four answers and every one of
/// them has to land somewhere: three in the destination the caller wired up,
/// and the fourth in the app itself. A row that swallowed a tap would be
/// invisible in a screenshot and obvious to the first person handed the phone.
void main() {
  late AppDatabase db;

  /// What the flow was asked to open, if anything.
  String? opened;

  setUp(() {
    db = AppDatabase.openInMemory();
    opened = null;
  });

  tearDown(() => db.dispose());

  /// A screen with one button on it, so the introduction has something to be
  /// pushed over and something to come back to. Pushing it as `home` would
  /// leave the flow as the only route in the navigator, and "leaves" is the
  /// behaviour every test here is about.
  Widget host({ThemeData? theme}) => MultiProvider(
    providers: [Provider<AppDatabase>.value(value: db)],
    child: MaterialApp(
      theme: theme ?? AppTheme.dark(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showIntro(
              context,
              onImportFromPhone: () async => opened = 'phone',
              onConnectComputer: () async => opened = 'computer',
              onExplorePlugins: () async => opened = 'plugins',
            ),
            child: const Text('Open the introduction'),
          ),
        ),
      ),
    ),
  );

  Future<void> openIntro(WidgetTester tester, {ThemeData? theme}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(host(theme: theme));
    await tester.tap(find.text('Open the introduction'));
    await tester.pumpAndSettle();
  }

  /// Walks to the last page, which is the chooser.
  Future<void> reachTheChooser(WidgetTester tester) async {
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text("WHERE'S YOUR\nMUSIC?"), findsOneWidget);
  }

  group('whether it needs to be shown at all', () {
    test('a database nobody has been introduced on says yes', () {
      expect(introNeeded(db), isTrue);
    });

    test('and says no once it has been written down', () {
      markIntroSeen(db);
      expect(introNeeded(db), isFalse);
      expect(db.getBoolSetting(SettingKeys.introDone), isTrue);
      expect(db.getIntSetting(SettingKeys.introVersion), kIntroVersion);
    });

    test('an older introduction than this build carries is offered again', () {
      // The upgrade path, proven before anything depends on it. A build that
      // adds a whole new kind of source has something to say to somebody who
      // was introduced before it existed, and the flag on its own cannot tell
      // that person apart from a stranger.
      db
        ..setBoolSetting(SettingKeys.introDone, true)
        ..setIntSetting(SettingKeys.introVersion, kIntroVersion - 1);
      expect(introNeeded(db), isTrue);
    });
  });

  group('what it says', () {
    testWidgets('it opens on the thesis and reaches the account page', (
      tester,
    ) async {
      await openIntro(tester);

      expect(
        find.text('YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      // The one fact a stranger will otherwise spend the first minute of the
      // beta looking for.
      expect(find.text('NOTHING TO\nSIGN UP FOR.'), findsOneWidget);
      expect(find.text('No account'), findsOneWidget);
      expect(find.text('No cloud library'), findsOneWidget);
      expect(find.text('No subscription'), findsOneWidget);
    });

    testWidgets('skip is on every page, including the chooser', (tester) async {
      await openIntro(tester);
      expect(find.text('Skip'), findsOneWidget);

      await reachTheChooser(tester);
      expect(find.text('Skip'), findsOneWidget);
      expect(find.text("I'll do this later"), findsOneWidget);
    });

    testWidgets('it draws on the light ground too', (tester) async {
      // The app defaults to `ThemeMode.system`, so a page that only works on
      // the dark ground is a page half the testers will see broken.
      await openIntro(tester, theme: AppTheme.light());
      expect(
        find.text('YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('it does not fall over in a desktop-sized window', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(host());
      await tester.tap(find.text('Open the introduction'));
      await tester.pumpAndSettle();

      expect(
        find.text('YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('reduce motion still gets from page to page', (tester) async {
      // Not a cosmetic difference: `animateToPage` on a zero duration is an
      // assertion failure rather than a jump, so the reduce-motion path is a
      // different branch and has to be walked.
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MediaQuery(
          // The size has to be restated as well as the flag: this `MediaQuery`
          // is the one the app reads, so a default `MediaQueryData` would hand
          // the flow a zero-width window to lay itself out in.
          data: const MediaQueryData(
            size: Size(390, 844),
            disableAnimations: true,
          ),
          child: host(),
        ),
      );
      await tester.tap(find.text('Open the introduction'));
      await tester.pumpAndSettle();
      await reachTheChooser(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('however it is left, it is written down', () {
    testWidgets('skipping is an answer', (tester) async {
      await openIntro(tester);
      expect(introNeeded(db), isTrue, reason: 'not answered yet');

      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();

      expect(introNeeded(db), isFalse);
      // And it has actually gone, rather than merely recorded itself.
      expect(
        find.text('YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.'),
        findsNothing,
      );
      expect(find.text('Open the introduction'), findsOneWidget);
    });

    testWidgets('reaching the end and choosing a source is an answer', (
      tester,
    ) async {
      await openIntro(tester);
      await reachTheChooser(tester);
      expect(introNeeded(db), isTrue, reason: 'not answered yet');

      await tester.tap(find.text('A computer'));
      await tester.pumpAndSettle();

      expect(introNeeded(db), isFalse);
    });

    testWidgets('the system back gesture is an answer', (tester) async {
      // The path nobody plans for. Android's back gesture and iOS's edge swipe
      // pop the route without going anywhere near a button, and an
      // introduction that only writes itself down from its own controls comes
      // back tomorrow for everybody who left that way.
      await openIntro(tester);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.pop();
      await tester.pumpAndSettle();

      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
    });
  });

  group('every answer in the chooser goes somewhere', () {
    /// Taps one row and reports what the flow did with it.
    Future<void> choose(WidgetTester tester, String label) async {
      await openIntro(tester);
      await reachTheChooser(tester);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    testWidgets('on this phone', (tester) async {
      await choose(tester, 'On this phone');
      expect(opened, 'phone');
      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
    });

    testWidgets('a computer', (tester) async {
      await choose(tester, 'A computer');
      expect(opened, 'computer');
      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
    });

    testWidgets('plugins', (tester) async {
      await choose(tester, 'Plugins');
      expect(opened, 'plugins');
      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
    });

    testWidgets("I'll do this later goes straight into the app", (
      tester,
    ) async {
      await choose(tester, "I'll do this later");
      expect(opened, isNull, reason: 'later opens nothing at all');
      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
    });

    testWidgets('a destination nobody wired up still lets go of the app', (
      tester,
    ) async {
      // The state this feature ships in until the on-phone import lands. A row
      // whose destination is missing must not be a row that eats the tap and
      // leaves somebody looking at the same screen — it lands in the working
      // app, which is where "later" goes.
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [Provider<AppDatabase>.value(value: db)],
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showIntro(context),
                  child: const Text('Open the introduction'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open the introduction'));
      await tester.pumpAndSettle();
      await reachTheChooser(tester);
      await tester.tap(find.text('On this phone'));
      await tester.pumpAndSettle();

      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the desktop ending', () {
    String? foundMusic;

    Widget desktopHost() => MultiProvider(
      providers: [Provider<AppDatabase>.value(value: db)],
      child: MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDesktopIntro(
                context,
                onFindMusic: () async => foundMusic = 'found',
              ),
              child: const Text('Open the introduction'),
            ),
          ),
        ),
      ),
    );

    setUp(() => foundMusic = null);

    Future<void> openDesktopIntro(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(desktopHost());
      await tester.tap(find.text('Open the introduction'));
      await tester.pumpAndSettle();
    }

    testWidgets('reaches one answer instead of a three-way chooser', (
      tester,
    ) async {
      await openDesktopIntro(tester);
      expect(
        find.text('YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      expect(find.text("LET'S FIND\nYOUR MUSIC."), findsOneWidget);
      expect(find.text("WHERE'S YOUR\nMUSIC?"), findsNothing);
      expect(find.text('On this phone'), findsNothing);
    });

    testWidgets("the one button leaves and opens what it was given", (
      tester,
    ) async {
      await openDesktopIntro(tester);
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      await tester.tap(find.text("Let's go"));
      await tester.pumpAndSettle();

      expect(foundMusic, 'found');
      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
    });

    testWidgets('Return presses the one button on the last page', (
      tester,
    ) async {
      // What "the primary action" means changes from page to page, and on the
      // desktop ending's last page it is not Next — there is no Next there —
      // it is the single "Let's go". Return has to follow the button rather
      // than the page number.
      await openDesktopIntro(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text("LET'S FIND\nYOUR MUSIC."), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(foundMusic, 'found');
      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
    });

    testWidgets('skip still works on the desktop ending', (tester) async {
      await openDesktopIntro(tester);
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();

      expect(foundMusic, isNull);
      expect(introNeeded(db), isFalse);
    });
  });

  group('the keyboard, which is the only thing a desk has', () {
    /// The introduction is the first screen a stranger meets, and until this
    /// group existed not one of its controls answered a key. On a Mac that is
    /// not a missing refinement: Apple treats Return activating the default
    /// action and Escape backing out as a floor, so a first launch that ignores
    /// both reads as broken rather than as minimal. Nothing here is macOS-only
    /// — the Windows and Linux builds gain exactly as much.
    testWidgets('Return goes on to the next page', (tester) async {
      await openIntro(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.text('NOTHING TO\nSIGN UP FOR.'), findsOneWidget);
    });

    testWidgets('the arrow keys walk both ways', (tester) async {
      await openIntro(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(find.text('NOTHING TO\nSIGN UP FOR.'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(
        find.text('YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.'),
        findsOneWidget,
      );
    });

    testWidgets('an arrow off either end of the flow is simply nothing', (
      tester,
    ) async {
      // `_goTo` is the one place that knows a page number can be out of range,
      // which is what lets every caller stay arithmetic. Left on the first page
      // must not throw and must not leave.
      await openIntro(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();

      expect(
        find.text('YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      expect(introNeeded(db), isTrue, reason: 'it has not been left');
    });

    testWidgets('Escape is Skip, and is written down like every other exit', (
      tester,
    ) async {
      await openIntro(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(introNeeded(db), isFalse);
      expect(find.text('Open the introduction'), findsOneWidget);
    });

    testWidgets('Return on the chooser chooses nothing', (tester) async {
      // The one page with no default action. Four rows and none of them is the
      // primary one — picking a source because somebody pressed Return would be
      // answering the only question this flow exists to ask on their behalf.
      await openIntro(tester);
      await reachTheChooser(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.text("WHERE'S YOUR\nMUSIC?"), findsOneWidget);
      expect(opened, isNull);
      expect(introNeeded(db), isTrue, reason: 'nothing has been answered');
    });

    testWidgets('the page bars are controls, and each one goes to its page', (
      tester,
    ) async {
      // The house rule this screen is the pilot for: anything that shows you
      // where you are should also take you there. Each bar is a real control
      // on a machine with a pointer, and the suite runs on one.
      //
      // Found by key rather than by type. Counting
      // `FocusableActionDetector`s was the first way this was written, on the
      // reasoning that the bars were the only focusable things in the flow —
      // which was true for about an hour, until `AppButton` became focusable
      // and Skip and Next joined them. A finder that any unrelated widget can
      // invalidate is not a finder.
      await openIntro(tester);

      for (var page = 0; page < 3; page++) {
        expect(find.byKey(introPageBarKey(page)), findsOneWidget);
      }

      await tester.tap(find.byKey(introPageBarKey(2)));
      await tester.pumpAndSettle();
      expect(find.text("WHERE'S YOUR\nMUSIC?"), findsOneWidget);

      await tester.tap(find.byKey(introPageBarKey(0)));
      await tester.pumpAndSettle();
      expect(
        find.text('YOUR MUSIC.\nYOUR SOURCES.\nONE PLAYER.'),
        findsOneWidget,
      );
    });

    testWidgets('a focused bar answers Return itself', (tester) async {
      // Shortcuts resolve from the focused node upwards, so the bar's own
      // Return binding has to be the nearer one — otherwise Return on a bar
      // somebody has tabbed to would run the flow's primary action and go to
      // the page *after* the one they were pointing at.
      await openIntro(tester);

      Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(introPageBarKey(2)),
            matching: find.byType(GestureDetector),
          ),
        ),
      ).requestFocus();
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(find.text("WHERE'S YOUR\nMUSIC?"), findsOneWidget);
    });
  });
}
