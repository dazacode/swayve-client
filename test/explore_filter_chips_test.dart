import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/search/search_model.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/explore/active_filter_chips.dart';

/// Why the results are the results, said out loud and undone in one tap.
///
/// Most of what is worth asserting here is about a distinction that is very
/// easy to lose and very expensive to lose: [SearchFilters.sourceIds] is null
/// for *every source* and the empty set for *none*, and those two produce
/// opposite pages. A chip row that collapsed them would either announce a
/// narrowing that is not happening or stay silent about the one narrowing that
/// empties the screen.
void main() {
  SearchSource source(String id, String name) => SearchSource(
        id: id,
        name: name,
        availability: SourceAvailability.ready,
        contentTypes: const {SearchContentType.songs},
        canSearch: true,
      );

  final phone = source('this-device', 'This iPhone');
  final desktop = source('dev-1', "Sean's PC");
  final soundcloud = source('plugin.sc', 'SoundCloud');
  final sources = [phone, desktop, soundcloud];

  group('what counts as narrowing', () {
    test('nothing is narrowing an untouched search', () {
      expect(describeFilters(SearchFilters.none, sources), isEmpty);
    });

    test('every source is not a narrowing, and draws no chip', () {
      // Null means every source, including ones installed tomorrow. There is
      // nothing to undo, so there is nothing to say.
      expect(SearchFilters.none.sourceIds, isNull);
      expect(describeFilters(SearchFilters.none, sources), isEmpty);
    });

    test('no sources at all is a narrowing, and says so', () {
      final none = SearchFilters.none.copyWith(sourceIds: const <String>{});

      final active = describeFilters(none, sources);

      expect(active.map((f) => f.label), ['No sources']);
      expect(
        active.single.without.sourceIds,
        isNull,
        reason: 'Undoing "no sources" is every source. Anything else would '
            'leave the page empty with the explanation removed.',
      );
    });

    test('a chosen subset draws one named chip each', () {
      final two = SearchFilters.none.copyWith(
        sourceIds: {phone.id, soundcloud.id},
      );

      final active = describeFilters(two, sources);

      expect(active.map((f) => f.label), ['This iPhone', 'SoundCloud']);
    });

    test('an id with no source behind it is dropped rather than shown', () {
      // A plugin uninstalled while its id was still in the selection. `dev-9 ×`
      // is not something anybody can act on.
      final stale = SearchFilters.none.copyWith(
        sourceIds: {phone.id, 'dev-9'},
      );

      expect(
        describeFilters(stale, sources).map((f) => f.label),
        ['This iPhone'],
      );
    });

    test('removing the last source chip means every source, not none', () {
      final one = SearchFilters.none.copyWith(sourceIds: {phone.id});

      final without = describeFilters(one, sources).single.without;

      expect(
        without.sourceIds,
        isNull,
        reason: 'A × on a chip is an undo of the narrowing it names. Landing '
            'on the empty set would make the row s own affordance the one '
            'action nobody wants.',
      );
      expect(without.isNarrowed, isFalse);
    });

    test('every other facet gets a chip and gives it back', () {
      final narrowed = SearchFilters.none.copyWith(
        contentTypes: {SearchContentType.songs},
        language: 'ja',
        availability: AvailabilityFilter.playableNow,
        downloadedOnly: true,
        includeExplicit: false,
        sort: SearchSort.title,
      );

      final active = describeFilters(narrowed, sources);

      expect(
        active.map((f) => f.label),
        ['Songs', 'ja', 'Playable now', 'Downloaded', 'No explicit',
          'Sorted by title'],
      );
      // Each chip hands back the filters with exactly its own narrowing lifted
      // and nothing else touched.
      expect(active.first.without.contentTypes, isEmpty);
      expect(active.first.without.language, 'ja');
      expect(active[1].without.language, isNull);
      expect(active[1].without.availability, AvailabilityFilter.playableNow);
    });
  });

  group('the row', () {
    Widget host(Widget child) => MediaQuery(
          data: const MediaQueryData(size: Size(420, 900)),
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: Scaffold(body: child),
          ),
        );

    testWidgets('is not drawn at all when nothing is narrowing',
        (tester) async {
      await tester.pumpWidget(
        host(
          ActiveFilterChips(
            filters: SearchFilters.none,
            sources: sources,
            onChanged: (_) {},
          ),
        ),
      );

      expect(find.byType(ListView), findsNothing);
    });

    testWidgets('draws a chip per narrowing and removes the one tapped',
        (tester) async {
      var current = SearchFilters.none.copyWith(
        contentTypes: {SearchContentType.songs},
        sourceIds: {soundcloud.id},
      );

      await tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (context, setState) => ActiveFilterChips(
              filters: current,
              sources: sources,
              onChanged: (next) => setState(() => current = next),
            ),
          ),
        ),
      );

      expect(find.text('Songs'), findsOneWidget);
      expect(find.text('SoundCloud'), findsOneWidget);
      // Two narrowings, so the way out of both is offered.
      expect(find.text('Clear all'), findsOneWidget);

      await tester.tap(find.text('SoundCloud'));
      await tester.pumpAndSettle();

      expect(find.text('SoundCloud'), findsNothing);
      expect(find.text('Songs'), findsOneWidget);
      expect(
        current.sourceIds,
        isNull,
        reason: 'Removing the only source chip stops narrowing by source.',
      );
      expect(
        find.text('Clear all'),
        findsNothing,
        reason: 'One chip left is one tap from gone. A second control doing the '
            'same job eight pixels away is clutter.',
      );
    });

    testWidgets('clear all leaves every source searchable', (tester) async {
      // The one place this could plausibly go wrong: "clear the filters" and
      // "clear the sources" are different sentences, and only the first is what
      // this control means.
      var current = SearchFilters.none.copyWith(
        contentTypes: {SearchContentType.albums},
        sourceIds: const <String>{},
        sort: SearchSort.duration,
      );

      await tester.pumpWidget(
        host(
          StatefulBuilder(
            builder: (context, setState) => ActiveFilterChips(
              filters: current,
              sources: sources,
              onChanged: (next) => setState(() => current = next),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Clear all'));
      await tester.pumpAndSettle();

      expect(current.isNarrowed, isFalse);
      expect(current.sourceIds, isNull);
      expect(current.contentTypes, isEmpty);
      expect(current.sort, SearchSort.relevance);
    });
  });
}
