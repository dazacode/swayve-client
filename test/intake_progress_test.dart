import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/intake.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/intake/intake_service.dart';
import 'package:music_sync/features/setup/intake_progress_view.dart';
import 'package:provider/provider.dart';

/// Feedback while somebody's files are being moved.
///
/// All of this exists for one failure: deciding, four minutes in, that the app
/// has hung — and force-quitting it in the middle of a transfer. A bar alone
/// cannot prevent that, because a single large file holds it still for seconds
/// at a time, so what is really being tested here is whether the screen keeps
/// visibly moving and whether it admits to trouble while the trouble is
/// happening rather than in a summary twenty minutes later.
const _mb = 1024 * 1024;

final _start = DateTime(2026, 8, 14, 3);

IntakeProgress progress({
  int total = 100,
  int totalBytes = 100 * _mb,
  int done = 10,
  int doneBytes = 10 * _mb,
  int duplicates = 0,
  int failed = 0,
  String? current,
  List<IntakeEvent> log = const [],
  List<IntakeEvent> problems = const [],
  int dropped = 0,
  IntakeMode mode = IntakeMode.move,
}) =>
    IntakeProgress(
      batch: 'b1',
      mode: mode,
      startedAt: _start,
      totalFiles: total,
      totalBytes: totalBytes,
      doneFiles: done,
      doneBytes: doneBytes,
      duplicateFiles: duplicates,
      failedFiles: failed,
      skippedFiles: 0,
      currentPath: current,
      log: log,
      problems: problems,
      problemsDropped: dropped,
    );

IntakeBatch batch({
  IntakeState state = IntakeState.running,
  IntakeMode mode = IntakeMode.move,
  int total = 100,
  int totalBytes = 100 * _mb,
  int done = 10,
  int doneBytes = 10 * _mb,
  int duplicates = 0,
  int failed = 0,
  List<String> roots = const [r'D:\Music'],
}) =>
    IntakeBatch(
      id: 'b1',
      mode: mode,
      state: state,
      roots: roots,
      startedAt: _start,
      totalFiles: total,
      totalBytes: totalBytes,
      doneFiles: done,
      doneBytes: doneBytes,
      duplicateFiles: duplicates,
      failedFiles: failed,
    );

IntakeEvent event(
  IntakeOutcome outcome,
  String path, {
  String? detail,
}) =>
    IntakeEvent(
      at: _start,
      outcome: outcome,
      sourcePath: path,
      detail: detail,
    );

void main() {
  group('the rate and what is left', () {
    test('is null before there is enough of a run to divide by', () {
      // One file in, half a second gone: any number here would be invented,
      // and an invented estimate is worse than none.
      expect(
        progress(doneBytes: _mb)
            .rateBytesPerSecond(_start.add(const Duration(milliseconds: 400))),
        isNull,
      );
      expect(
        progress(doneBytes: 0)
            .rateBytesPerSecond(_start.add(const Duration(seconds: 30))),
        isNull,
      );
    });

    test('averages over the run rather than sampling', () {
      // 10 MB in 10 seconds is 1 MB/s, whatever the last file happened to do.
      final rate = progress(doneBytes: 10 * _mb)
          .rateBytesPerSecond(_start.add(const Duration(seconds: 10)));
      expect(rate, closeTo(_mb.toDouble(), 1));
    });

    test('what is left follows from the rate', () {
      final left = progress(doneBytes: 10 * _mb, totalBytes: 100 * _mb)
          .remaining(_start.add(const Duration(seconds: 10)));
      // 90 MB left at 1 MB/s.
      expect(left, const Duration(seconds: 90));
    });

    test('a finished run has nothing left', () {
      expect(
        progress(doneBytes: 100 * _mb, totalBytes: 100 * _mb)
            .remaining(_start.add(const Duration(seconds: 10))),
        Duration.zero,
      );
    });

    test('an absurd estimate is withheld rather than shown', () {
      // A byte a second against a 40 GB library works out at years. Printing
      // it would be worse than saying nothing: it reads as a fault in the app
      // rather than as a slow disk.
      final crawling = progress(doneBytes: 10, totalBytes: 40 * 1024 * _mb)
          .remaining(_start.add(const Duration(seconds: 10)));
      expect(crawling, isNull);
    });
  });

  group('the screen while it runs', () {
    Widget host(Widget child) => MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Padding(padding: const EdgeInsets.all(24), child: child),
          ),
        );

    Future<void> pump(WidgetTester tester, Widget child) async {
      tester.view.physicalSize = const Size(1100, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host(child));
    }

    Widget view({
      IntakeBatch? b,
      IntakeProgress? p,
      String? destination = r'D:\Swayve',
      VoidCallback? onUndo,
    }) =>
        IntakeProgressView(
          batch: b ?? batch(),
          progress: p ?? progress(),
          destination: destination,
          onStop: () {},
          onDone: () {},
          onUndo: onUndo,
        );

    testWidgets('shows a bar, a percentage and both ways of counting',
        (tester) async {
      await pump(tester, view());

      expect(find.byType(ProgressLine), findsOneWidget);
      expect(find.text('10%'), findsOneWidget);
      expect(find.text('10 of 100 songs'), findsOneWidget);
      expect(find.textContaining('of 100 MB'), findsOneWidget);
    });

    testWidgets('names the file in hand, so a held bar still looks alive',
        (tester) async {
      await pump(
        tester,
        view(p: progress(current: r'D:\Music\In Rainbows\07 Reckoner.flac')),
      );

      expect(
        find.text(r'D:\Music\In Rainbows\07 Reckoner.flac'),
        findsOneWidget,
      );
    });

    testWidgets('failures are reported while they are happening',
        (tester) async {
      // Not saved for the summary. A run quietly failing every file must not
      // look identical to one that is working, for the twenty minutes it takes
      // to finish.
      await pump(
        tester,
        view(b: batch(failed: 3), p: progress(failed: 3)),
      );

      expect(
        find.text('3 SONGS COULD NOT BE BROUGHT IN'),
        findsOneWidget,
      );
    });

    testWidgets('says stopping is safe, in the words of the mode chosen',
        (tester) async {
      await pump(tester, view(b: batch(mode: IntakeMode.copy)));
      expect(find.textContaining('original files are not being changed'),
          findsOneWidget);

      await pump(tester, view(b: batch(mode: IntakeMode.move)));
      expect(find.textContaining('Everything already moved stays moved'),
          findsOneWidget);
    });
  });

  group('details', () {
    late AppDatabase db;
    late LibraryStore library;

    setUp(() {
      db = AppDatabase.openInMemory();
      library = LibraryStore(db)..reload();
    });

    tearDown(() => db.dispose());

    Widget host(Widget child) => MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              // The outcome screen reads the library's own shape once a run
              // is done, same as `phone_import_test.dart`'s host does for the
              // phone side of the same reveal.
              child: ChangeNotifierProvider<LibraryStore>.value(
                value: library,
                child: child,
              ),
            ),
          ),
        );

    Future<void> pump(WidgetTester tester, Widget child) async {
      tester.view.physicalSize = const Size(1100, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host(child));
    }

    Widget view({IntakeBatch? b, IntakeProgress? p}) => IntakeProgressView(
          batch: b ?? batch(),
          progress: p ?? progress(),
          destination: r'D:\Swayve',
          onStop: () {},
          onDone: () {},
          onUndo: null,
        );

    testWidgets('are shut by default — technical detail is opt-in',
        (tester) async {
      await pump(
        tester,
        view(
          b: batch(failed: 1),
          p: progress(
            failed: 1,
            problems: [
              event(IntakeOutcome.failed, r'D:\x.mp3',
                  detail: 'Access is denied'),
            ],
          ),
        ),
      );

      expect(find.text('DETAILS'), findsOneWidget);
      expect(find.text('Access is denied'), findsNothing);
      expect(find.text(r'D:\Swayve'), findsNothing);
    });

    testWidgets('opening shows which files failed and why', (tester) async {
      await pump(
        tester,
        view(
          b: batch(failed: 2),
          p: progress(
            failed: 2,
            problems: [
              event(IntakeOutcome.failed, r'D:\locked.mp3',
                  detail: 'Access is denied'),
              event(IntakeOutcome.failed, r'D:\gone.flac',
                  detail: 'The system cannot find the file specified'),
            ],
          ),
        ),
      );

      await tester.tap(find.text('DETAILS'));
      await tester.pumpAndSettle();

      expect(find.text(r'D:\locked.mp3'), findsOneWidget);
      expect(find.text('Access is denied'), findsOneWidget);
      expect(find.text(r'D:\gone.flac'), findsOneWidget);
      // The label and its count are separate widgets in a UtilityLabel.
      expect(find.textContaining('PROBLEMS', findRichText: true), findsOneWidget);
    });

    testWidgets('a truncated problem list says how many it is not showing',
        (tester) async {
      await pump(
        tester,
        view(
          b: batch(failed: 45),
          p: progress(
            failed: 45,
            problems: [event(IntakeOutcome.failed, r'D:\a.mp3', detail: 'no')],
            dropped: 44,
          ),
        ),
      );

      await tester.tap(find.text('DETAILS'));
      await tester.pumpAndSettle();

      // A list that just stops reads as the whole truth. This one does not.
      expect(find.text('and 44 more'), findsOneWidget);
      expect(find.textContaining('PROBLEMS', findRichText: true), findsOneWidget);
      expect(find.textContaining('45', findRichText: true), findsWidgets);
    });

    testWidgets('recent activity names an outcome, never a colour alone',
        (tester) async {
      await pump(
        tester,
        view(
          p: progress(
            log: [
              event(IntakeOutcome.done, r'D:\one.mp3'),
              event(IntakeOutcome.duplicate, r'D:\two.mp3'),
              event(IntakeOutcome.failed, r'D:\three.mp3'),
            ],
          ),
        ),
      );

      await tester.tap(find.text('DETAILS'));
      await tester.pumpAndSettle();

      expect(find.text('brought in'), findsOneWidget);
      expect(find.text('already had'), findsOneWidget);
      expect(find.text('failed'), findsOneWidget);
    });

    testWidgets('carries the facts somebody would paste into a message',
        (tester) async {
      await pump(tester, view());

      await tester.tap(find.text('DETAILS'));
      await tester.pumpAndSettle();

      expect(find.text(r'D:\Swayve'), findsOneWidget);
      expect(find.text('Move'), findsOneWidget);
      expect(find.text('b1'), findsOneWidget);
    });

    testWidgets('survive the run finishing, so a summary can be looked into',
        (tester) async {
      await pump(
        tester,
        view(
          b: batch(state: IntakeState.done, failed: 1),
          p: progress(
            failed: 1,
            problems: [
              event(IntakeOutcome.failed, r'D:\locked.mp3', detail: 'Denied'),
            ],
          ),
        ),
      );

      expect(find.text('YOUR MUSIC\nIS HERE.'), findsOneWidget);
      await tester.tap(find.text('DETAILS'));
      await tester.pumpAndSettle();
      expect(find.text(r'D:\locked.mp3'), findsOneWidget);
    });
  });
}
