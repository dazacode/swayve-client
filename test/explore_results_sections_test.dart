import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/search/search_model.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/services/player_controller.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/explore/unified_results_view.dart';
import 'package:provider/provider.dart';

/// What a federated search draws once the answers are in.
///
/// The ranking, the merging and the asking are the coordinator's and are tested
/// next door. These are the four things only the interface can get wrong, and
/// each of them was a real bug in the version before this one:
///
/// * a run of plugin results headed `NOT CONNECTED` — the source of a result is
///   now carried on the result, and this asserts that the heading is that name
///   and not something inferred;
/// * `NO MATCHES.` set at hero scale over a search that two services were still
///   answering;
/// * a Top Result section filled with the first song, which teaches people that
///   the Top Result means nothing;
/// * an empty page after somebody deselected every source, explained as though
///   their query had failed.
void main() {
  Track song(String id, {required String title}) => Track(
    id: id,
    hash: 'hash-$id',
    title: title,
    artist: 'Aster Vale',
    albumArtist: 'Aster Vale',
    album: 'Longwave',
    duration: const Duration(minutes: 3),
    format: 'flac',
    fileSize: 4096,
    sourcePath: '/music/$id.flac',
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  SearchSource source(String id, String name) => SearchSource(
    id: id,
    name: name,
    availability: SourceAvailability.ready,
    contentTypes: const {SearchContentType.songs},
    canSearch: true,
  );

  ResolvedTrack resolved(Track track, {List<SearchSource> from = const []}) =>
      ResolvedTrack(best: track, sources: from, score: 1);

  late AppDatabase db;
  late LibraryStore library;
  late PlayerController player;

  setUp(() {
    db = AppDatabase.openInMemory();
    library = LibraryStore(db);
    player = PlayerController(library: library, database: db);
  });

  tearDown(() {
    player.dispose();
    db.dispose();
  });

  /// The app around the results, minus everything they do not touch. The role
  /// is the computer's, which is what leaves `MobileController` out: none of
  /// these assertions are about a sync affordance, and standing one up costs a
  /// temporary directory and a database of its own.
  Widget host(Widget child) {
    return MultiProvider(
      providers: [
        Provider<AppRole>.value(value: AppRole.desktop),
        ChangeNotifierProvider<LibraryStore>.value(value: library),
        ChangeNotifierProvider<PlayerController>.value(value: player),
      ],
      child: MediaQuery(
        data: const MediaQueryData(size: Size(420, 900)),
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(body: child),
        ),
      ),
    );
  }

  Widget view(
    UnifiedSearchResults results, {
    SearchContentType? contentType,
    bool noSourcesSelected = false,
  }) => UnifiedResultsView(
    results: results,
    contentType: contentType,
    onSeeAll: (_) {},
    noSourcesSelected: noSourcesSelected,
    onSelectAllSources: () {},
    noMatchesMessage: 'Nothing you can reach right now matches "wave".',
  );

  group('source headings', () {
    testWidgets('name the source that answered, one heading each', (
      tester,
    ) async {
      // The bug this replaces: every one of these rows came back from a plugin,
      // and every one of them was filed under a single heading that read
      // `NOT CONNECTED` because a plugin's origin matched no registered device.
      // Two sources answered, so there are two headings, and they say what the
      // person calls those sources.
      final soundcloud = source('plugin.sc', 'SoundCloud');
      final desktop = source('dev-1', "Sean's PC");

      await tester.pumpWidget(
        host(
          view(
            UnifiedSearchResults(
              songs: [resolved(song('a', title: 'Longwave'))],
              bySource: [
                SourceSection(
                  source: soundcloud,
                  results: [
                    resolved(song('a', title: 'Longwave'), from: [soundcloud]),
                    resolved(
                      song('b', title: 'Longwave (edit)'),
                      from: [soundcloud],
                    ),
                  ],
                ),
                SourceSection(
                  source: desktop,
                  results: [
                    resolved(
                      song('c', title: 'Longwave (master)'),
                      from: [desktop],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );

      // Uppercased by [UtilityLabel] rather than by the caller, and followed by
      // the count in the product's own slash form.
      expect(find.textContaining('SOUNDCLOUD'), findsOneWidget);
      expect(find.textContaining("SEAN'S PC"), findsOneWidget);
      expect(find.textContaining('NOT CONNECTED'), findsNothing);
    });

    testWidgets('carry their own count', (tester) async {
      final soundcloud = source('plugin.sc', 'SoundCloud');

      await tester.pumpWidget(
        host(
          view(
            UnifiedSearchResults(
              songs: [resolved(song('a', title: 'Longwave'))],
              bySource: [
                SourceSection(
                  source: soundcloud,
                  results: [
                    for (var i = 0; i < 3; i++)
                      resolved(
                        song('s$i', title: 'Longwave $i'),
                        from: [soundcloud],
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );

      expect(
        find.textContaining('SOUNDCLOUD  /  3'),
        findsOneWidget,
        reason:
            'The count belongs to the source that produced the run, not to '
            'the merged answer above it.',
      );
    });
  });

  group('while somebody is still answering', () {
    testWidgets('nothing shouts NO MATCHES', (tester) async {
      final soundcloud = source('plugin.sc', 'SoundCloud');

      await tester.pumpWidget(
        host(
          view(
            UnifiedSearchResults(
              isSettled: false,
              stillAnswering: [soundcloud],
            ),
          ),
        ),
      );

      // The headline is set at hero scale — it is the loudest thing the screen
      // ever says — and a search that is one round trip from succeeding must
      // not be described as having failed.
      expect(find.byType(EmptyState), findsNothing);
      expect(find.textContaining('MATCHES'), findsNothing);
    });

    testWidgets('and it does once everybody has', (tester) async {
      await tester.pumpWidget(host(view(UnifiedSearchResults.empty)));

      expect(find.byType(EmptyState), findsOneWidget);
      expect(find.textContaining('MATCHES'), findsOneWidget);
      expect(
        find.textContaining('Nothing you can reach right now matches "wave".'),
        findsOneWidget,
      );
    });
  });

  group('no sources selected', () {
    testWidgets('is explained as itself, not as a failed search', (
      tester,
    ) async {
      // The empty set and null are different, and this is where the difference
      // becomes something somebody reads. Somebody who hit Clear caused this
      // page, and telling them their query matched nothing would send them off
      // to re-type a query that was never the problem.
      await tester.pumpWidget(
        host(view(UnifiedSearchResults.empty, noSourcesSelected: true)),
      );

      expect(find.textContaining('SOURCES'), findsOneWidget);
      expect(
        find.textContaining('Nothing you can reach right now'),
        findsNothing,
      );
      expect(find.text('Search everything'), findsOneWidget);
    });
  });

  group('the top result', () {
    testWidgets('is drawn only when the search produced one', (tester) async {
      final soundcloud = source('plugin.sc', 'SoundCloud');
      final results = UnifiedSearchResults(
        topResult: resolved(song('a', title: 'Longwave'), from: [soundcloud]),
        songs: [resolved(song('b', title: 'Longwave (edit)'))],
      );

      await tester.pumpWidget(host(view(results)));

      expect(find.textContaining('TOP RESULT'), findsOneWidget);
    });

    testWidgets('is absent rather than filled with the first song', (
      tester,
    ) async {
      // Null means "nothing stood clearly above the rest". Promoting the head
      // of the songs list into the slot would make the section always present
      // and never meaningful, which is the same as teaching people to skip it.
      final results = UnifiedSearchResults(
        songs: [
          resolved(song('a', title: 'Longwave')),
          resolved(song('b', title: 'Longwave (edit)')),
        ],
      );

      await tester.pumpWidget(host(view(results)));

      expect(find.textContaining('TOP RESULT'), findsNothing);
      expect(find.textContaining('SONGS'), findsOneWidget);
    });
  });

  group('a recording that is in more than one place', () {
    testWidgets('is one row, with the other holders named under it', (
      tester,
    ) async {
      final phone = source('this-device', 'This iPhone');
      final soundcloud = source('plugin.sc', 'SoundCloud');
      final track = song('a', title: 'Longwave');

      await tester.pumpWidget(
        host(
          view(
            UnifiedSearchResults(
              songs: [
                ResolvedTrack(
                  best: track,
                  alternates: [song('a-sc', title: 'Longwave')],
                  sources: [phone, soundcloud],
                  score: 1,
                ),
              ],
            ),
          ),
        ),
      );

      // One row for the recording, not one per copy — the whole point of
      // resolving them — and one quiet line saying where else it is.
      expect(find.text('Longwave'), findsOneWidget);
      expect(find.text('Also on SoundCloud'), findsOneWidget);
      expect(
        find.textContaining('This iPhone'),
        findsNothing,
        reason:
            'The first source is the one the row already plays from. '
            'Naming it again would read as the song being somewhere else.',
      );
    });
  });
}
