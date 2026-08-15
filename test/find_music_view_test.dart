import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/desktop/intake/music_place.dart';
import 'package:music_sync/features/setup/find_music_view.dart';
import 'package:path/path.dart' as p;

/// The screen that answers "where is your music?" on somebody's behalf.
///
/// The failures worth guarding are the ones that would send a person back to
/// the problem they came here with: a sweep that looks stalled, a place that
/// is silently omitted, and a total they have to work out themselves.
MusicPlace place(
  String path, {
  int files = 100,
  int bytes = 1024 * 1024 * 1024,
  MusicPlaceKind kind = MusicPlaceKind.swept,
  List<String> samples = const [],
  bool already = false,
}) =>
    MusicPlace(
      path: path,
      fileCount: files,
      totalBytes: bytes,
      kind: kind,
      sampleNames: samples,
      alreadyInLibrary: already,
    );

void main() {
  Widget host(Widget child) => MaterialApp(
        theme: AppTheme.dark(),
        home: Scaffold(
          body: Padding(padding: const EdgeInsets.all(24), child: child),
        ),
      );

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1100, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(child));
  }

  Widget view({
    bool sweeping = false,
    bool hasSwept = false,
    List<MusicPlace> places = const [],
    Set<String> selected = const {},
    String? currentPath,
    int filesSoFar = 0,
    ValueChanged<MusicPlace>? onToggle,
    VoidCallback? onSweep,
    VoidCallback? onContinue,
  }) =>
      FindMusicView(
        sweeping: sweeping,
        hasSwept: hasSwept,
        places: places,
        selected: selected,
        currentPath: currentPath,
        filesSoFar: filesSoFar,
        onToggle: onToggle ?? (_) {},
        onSweep: onSweep ?? () {},
        onStop: () {},
        onAddFolder: () {},
        onContinue: onContinue,
      );

  group('before anything has been looked for', () {
    testWidgets('offers to go and look rather than opening a picker',
        (tester) async {
      await pump(tester, view());

      // The whole premise: a folder picker here asks a question that has no
      // answer for somebody whose music is in five places.
      expect(find.text('Look for my music'), findsOneWidget);
      expect(find.textContaining('more than one folder'), findsOneWidget);
    });

    testWidgets('does not announce a failure before anything was attempted',
        (tester) async {
      await pump(tester, view());

      // The regression: the body used to bring its own display-scale headline
      // reading "NOTHING FOUND YET", stacked under the page's own — two hero
      // headlines at once, the second describing a search that had failed
      // rather than one nobody had started yet.
      expect(find.textContaining('NOTHING'), findsNothing);
      expect(find.textContaining('NO MUSIC'), findsNothing);
      expect(find.text("WHERE'S\nYOUR MUSIC?"), findsOneWidget);
    });

    testWidgets('one headline carries the page, whatever the state',
        (tester) async {
      for (final state in [
        (sweeping: true, swept: false, expected: 'LOOKING\nFOR MUSIC.'),
        (sweeping: false, swept: true, expected: 'NO MUSIC\nFOUND.'),
        (sweeping: false, swept: false, expected: "WHERE'S\nYOUR MUSIC?"),
      ]) {
        await pump(
          tester,
          view(sweeping: state.sweeping, hasSwept: state.swept),
        );
        expect(find.text(state.expected), findsOneWidget);
      }
    });
  });

  group('while sweeping', () {
    testWidgets('shows where it is and what it has, with no invented bar',
        (tester) async {
      await pump(
        tester,
        view(sweeping: true, currentPath: r'D:\', filesSoFar: 2847),
      );

      expect(find.textContaining(r'D:\'), findsOneWidget);
      expect(find.textContaining('2847 songs so far'), findsOneWidget);
      // There is no denominator until the walk is over, and a bar filling at
      // an invented rate is a lie told exactly when trust is being decided.
      expect(find.byType(ProgressLine), findsNothing);
    });

    testWidgets('results appear as they are found', (tester) async {
      await pump(
        tester,
        view(
          sweeping: true,
          places: [place(r'D:\Music', files: 3102)],
          selected: {r'D:\Music'},
        ),
      );

      expect(find.text(r'D:\Music'), findsOneWidget);
      expect(find.text('3102'), findsOneWidget);
    });
  });

  group('the results', () {
    testWidgets('a place already in the library is shown, not hidden',
        (tester) async {
      var toggled = 0;
      await pump(
        tester,
        view(
          hasSwept: true,
          places: [place(r'C:\Swayve', files: 900, already: true)],
          onToggle: (_) => toggled++,
        ),
      );

      // Omitting it would read as a sweep that missed the obvious folder.
      expect(find.text('ALREADY IN YOUR LIBRARY'), findsOneWidget);

      await tester.tap(find.text(r'C:\Swayve'));
      await tester.pump();
      expect(toggled, 0, reason: 'it is not on offer, so it cannot be ticked');
    });

    testWidgets('folder names stand in for whose music this is',
        (tester) async {
      await pump(
        tester,
        view(
          hasSwept: true,
          places: [
            place(r'D:\Music', samples: ['Radiohead', 'Aphex Twin', 'Burial']),
          ],
        ),
      );

      expect(find.text('Radiohead · Aphex Twin · Burial'), findsOneWidget);
    });

    testWidgets('the last two segments title the row, so two Music folders '
        'are told apart', (tester) async {
      // Built with the platform's own separator rather than written out as
      // Windows literals. `MusicPlace.shortName` splits on it, so a hard-coded
      // `C:\Users\norin\Music` is one long segment on a POSIX machine — the
      // trimming never happens, and the test measures the fixture rather than
      // the behaviour.
      final deep = p.join(p.separator, 'Users', 'norin', 'Music');
      final shallow = p.join(p.separator, 'Music');

      await pump(
        tester,
        view(hasSwept: true, places: [place(deep), place(shallow)]),
      );

      // A path with nothing to trim keeps all of itself: two segments is
      // already as short as it gets, and cutting it to `Music` would throw
      // away the only part that distinguishes it from the row above.
      expect(find.text(p.join('norin', 'Music')), findsOneWidget);
      expect(find.text(shallow), findsOneWidget);
    });
  });

  group('the running total', () {
    testWidgets('adds the ticked places up so nobody has to', (tester) async {
      await pump(
        tester,
        view(
          hasSwept: true,
          places: [
            place(r'D:\Music', files: 3102, bytes: 41 * 1024 * 1024 * 1024),
            place(r'C:\Users\n\Music', files: 684, bytes: 4 * 1024 * 1024 * 1024),
            place(r'E:\old', files: 412, bytes: 2 * 1024 * 1024 * 1024),
          ],
          selected: {r'D:\Music', r'C:\Users\n\Music'},
          onContinue: () {},
        ),
      );

      expect(find.textContaining('2 places · 3786 songs'), findsOneWidget);
      expect(find.text('Use 2 places'), findsOneWidget);
    });

    testWidgets('nothing ticked disables the way forward', (tester) async {
      await pump(
        tester,
        view(hasSwept: true, places: [place(r'D:\Music')]),
      );

      expect(find.text('Nothing chosen yet'), findsOneWidget);
      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(button.onPressed, isNull);
    });

    testWidgets('a place already in the library never counts toward the total',
        (tester) async {
      // It cannot be ticked, so a stale entry in the selection set must not
      // quietly inflate what the footer promises.
      await pump(
        tester,
        view(
          hasSwept: true,
          places: [place(r'C:\Swayve', files: 900, already: true)],
          selected: {r'C:\Swayve'},
        ),
      );

      expect(find.text('Nothing chosen yet'), findsOneWidget);
    });
  });

  group('after a sweep that found nothing', () {
    testWidgets('says so without blaming the person, and suggests why',
        (tester) async {
      await pump(tester, view(hasSwept: true));

      expect(find.textContaining('drive that was unplugged'), findsOneWidget);
      expect(find.text('Choose a folder'), findsOneWidget);
    });
  });
}
