/// What a federated search looks like once every source has had its say.
///
/// This used to be a private `_Results` inside `explore_screen.dart`, and it
/// drew one flat run of songs under one heading per library. That was the right
/// shape while a search was "the track table, filtered": every row came from
/// the same list and the heading was a note about where the file happened to
/// sit. It is the wrong shape now. A query goes to this phone, to every paired
/// computer that is awake and to every plugin that says it can answer, and the
/// answers come back at different speeds, in different quantities, from sources
/// that are named things a person recognises. A single flat list throws away
/// the one thing that was expensive to collect — who said what.
///
/// So the page has hierarchy: the one result most likely to be meant, then the
/// merged and ranked answer split by *kind*, then the same music split by
/// *source*. The two splits are not a duplication and their counts legitimately
/// disagree — `SONGS / 7` is what survived merging and ranking across every
/// source, and `SOUNDCLOUD / 12` is everything one source offered. Somebody
/// scanning for the record they meant reads the first; somebody who came here
/// specifically to see what a service has reads the second.
///
/// ## Why the heading is [SearchSource.name] and nothing else
///
/// The headings before this said `NOT CONNECTED / 7`, which was a lie told by
/// accident: plugin results were written into the track table and then bucketed
/// by `Track.originDeviceId`, and a plugin's origin resolved to no registered
/// device. The fix is not a better fallback string — it is that a result now
/// arrives carrying the source that produced it, and this file renders that and
/// only that. Nothing here knows the name of a single service, which is what
/// lets somebody install a plugin for something nobody has thought of yet and
/// see its name appear as a heading without a line of this file changing.
library;

import 'package:material_ui/material_ui.dart';

import '../../core/localization/title_display.dart';
import '../../core/models/track.dart';
import '../../core/search/search_model.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';

/// The results area of Explore, from the empty states up.
///
/// It owns the empty states as well as the sections, and that is deliberate:
/// "there is nothing to draw" has four different causes here — nobody has
/// answered yet, everybody has answered and none of them had it, the chosen
/// filter has no matches in it, and every source has been deliberately switched
/// off — and each of them wants different words. Deciding that in the screen
/// above meant four nested conditionals wrapped around one widget, and the one
/// that mattered most (still answering) was the easiest to get wrong.
class UnifiedResultsView extends StatelessWidget {
  const UnifiedResultsView({
    required this.results,
    required this.contentType,
    required this.onSeeAll,
    required this.noSourcesSelected,
    required this.onSelectAllSources,
    required this.noMatchesMessage,
    this.noMatchesActionLabel,
    this.onNoMatchesAction,
    this.footerSlivers = const [],
    this.queueTitle = 'Search results',
    this.titleDisplay = TitleDisplay.original,
    super.key,
  }) : _asSliver = false;

  /// The same results as one sliver, for a page that already owns the scroll
  /// view they belong in.
  ///
  /// Explore's results now sit among [AppPage]'s own slivers, under a
  /// navigation bar that collapses as they are read — so a `CustomScrollView`
  /// of this file's own would be a second scrollable nested inside the page's,
  /// with its own offset, its own bounce and its own idea of where the bottom
  /// is. The desktop's Search screen still hands this widget a box to fill and
  /// still gets the default constructor; nothing above the two differs beyond
  /// which of them is holding the scroll.
  const UnifiedResultsView.sliver({
    required this.results,
    required this.contentType,
    required this.onSeeAll,
    required this.noSourcesSelected,
    required this.onSelectAllSources,
    required this.noMatchesMessage,
    this.noMatchesActionLabel,
    this.onNoMatchesAction,
    this.footerSlivers = const [],
    this.queueTitle = 'Search results',
    this.titleDisplay = TitleDisplay.original,
    super.key,
  }) : _asSliver = true;

  /// Whether to yield one sliver or a scroll view of its own. See
  /// [UnifiedResultsView.sliver].
  final bool _asSliver;

  final UnifiedSearchResults results;

  /// Which kind of result the pill row has narrowed to, or null for *All*.
  ///
  /// A [SearchContentType] rather than the screen's own pill enum, so that this
  /// file does not have to import a private type back out of the screen it is
  /// drawn in — and so the mapping from "which pill is lit" to "which section
  /// is shown" stays one switch in one place.
  final SearchContentType? contentType;

  /// Lights the pill for a section, from that section's own *See all*.
  final ValueChanged<SearchContentType> onSeeAll;

  /// Whether the filters currently name the empty set of sources.
  ///
  /// Not the same as "no results", and it is drawn differently for the reason
  /// [SearchFilters.sourceIds] is nullable at all: somebody who has deselected
  /// every source is looking at an empty page they caused, and telling them
  /// "no matches" would send them off to re-type a query that was never the
  /// problem.
  final bool noSourcesSelected;

  /// Puts every source back — the one action worth offering on that state.
  final VoidCallback onSelectAllSources;

  /// The sentence under `NO MATCHES`, composed by the screen because it knows
  /// about hidden libraries and this does not.
  final String noMatchesMessage;
  final String? noMatchesActionLabel;
  final VoidCallback? onNoMatchesAction;

  /// Anything the screen wants at the foot of the list — today the load-more
  /// control, which belongs to the plugin catalogue's own paging rather than to
  /// the shape of the results.
  final List<Widget> footerSlivers;

  final String queueTitle;

  /// Which of a song's names to print.
  ///
  /// Handed in rather than read off [TitleDisplayController] here, so that this
  /// widget can be built with nothing above it — and because the rows
  /// themselves already resolve it for their own titles. The only name this
  /// file prints in its own right is the one at the top of the source chooser,
  /// and it would be a strange thing for that sheet to call a song by a
  /// different name than the row it was opened from.
  final TitleDisplay titleDisplay;

  /// How many rows a section shows before *See all*.
  ///
  /// Five rather than three: three is enough to make a section look like a
  /// teaser and not enough to answer an ordinary search without a second tap.
  /// The cap only exists in the *All* view — a pill that has been chosen shows
  /// everything it has.
  static const _preview = 5;

  @override
  Widget build(BuildContext context) {
    final slivers = _slivers(context);
    return _asSliver
        ? SliverMainAxisGroup(slivers: slivers)
        : CustomScrollView(slivers: slivers);
  }

  /// One of the empty states, given the height to centre itself in.
  ///
  /// `hasScrollBody: false` is load-bearing: [EmptyState] is a `Center` inside
  /// a `SingleChildScrollView`, and an unbounded sliver would let it collapse
  /// to its intrinsic height and stop centring. False gives it the viewport
  /// below whatever precedes it, and still lets it scroll when the words are
  /// too tall for a small phone in landscape.
  static Widget _fill(Widget child) =>
      SliverFillRemaining(hasScrollBody: false, child: child);

  List<Widget> _slivers(BuildContext context) {
    // Nothing on screen and somebody still out there. The headline is set at
    // hero scale — it is the loudest thing this screen ever says — and saying
    // it while a service is mid-round-trip is telling somebody their search
    // failed one second before it succeeds. The note above the results already
    // names who is still answering, so this state simply waits rather than
    // adding a second spinner to look at.
    if (results.isEmpty && !results.isSettled) return const [];

    if (results.isEmpty && noSourcesSelected) {
      return [
        _fill(
          EmptyState(
            headline: 'NO SOURCES\nSELECTED.',
            message: 'Every source is switched off in the filters, so there is '
                'nothing to search. Turning one back on is enough.',
            actionLabel: 'Search everything',
            onAction: onSelectAllSources,
          ),
        ),
      ];
    }

    if (results.isEmpty) {
      return [
        _fill(
          EmptyState(
            headline: 'NO\nMATCHES.',
            message: noMatchesMessage,
            actionLabel: noMatchesActionLabel,
            onAction: onNoMatchesAction,
          ),
        ),
      ];
    }

    final gutter = Layout.gutter(Layout.of(context));
    final headerPadding = EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs);
    // Rows carry 8pt of their own inside them, so a list padded to the gutter
    // would set its titles 8pt in from every other page's left margin.
    final rowPadding = EdgeInsets.symmetric(horizontal: gutter - AppSpace.xs);

    final slivers = <Widget>[];

    if (contentType == null) {
      // The one thing most likely to be what was meant.
      //
      // Drawn only when the search actually produced one. `topResult` is
      // nullable precisely so that "nothing stands clearly above the rest" can
      // be said, and promoting the first song into the slot instead would teach
      // people that the Top Result is merely the head of the list — which is
      // the same as teaching them to ignore it.
      final top = results.topResult;
      if (top != null) {
        slivers
          ..add(
            SliverPadding(
              padding: headerPadding,
              sliver: const SliverToBoxAdapter(
                child: UtilityLabel('Top result'),
              ),
            ),
          )
          ..addAll(
            _run(
              [top],
              // The heading is the prominence. The row itself is the ordinary
              // one, which is not a compromise: it is what keeps the heart, the
              // menu, the sync mark and the tap-to-play on the single result a
              // person is most likely to act on. A bespoke hero row here would
              // have had to reproduce all four, and would have drifted from
              // them by the second change to either.
              showSource: true,
              padding: rowPadding,
            ),
          )
          ..add(const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl)));
      }

      for (final section in _typeSections) {
        slivers.addAll(
          _typeSection(
            section,
            capped: true,
            headerPadding: headerPadding,
            rowPadding: rowPadding,
          ),
        );
      }

      slivers.addAll(
        _sourceSections(headerPadding: headerPadding, rowPadding: rowPadding),
      );
    } else {
      final chosen = _typeSections
          .firstWhere((section) => section.type == contentType);

      // Songs keep their source grouping when there is one, and that is the
      // whole of §1 in one branch: a run headed `SOUNDCLOUD / 12` is one search
      // presented honestly, where a run headed `Songs` above a second run
      // headed `Songs` would be the same music listed twice. Albums and artists
      // are never grouped — a discography legitimately spans two machines, and
      // splitting one artist under two headings would describe the storage
      // rather than the music.
      if (contentType == SearchContentType.songs &&
          results.bySource.isNotEmpty) {
        slivers.addAll(
          _sourceSections(headerPadding: headerPadding, rowPadding: rowPadding),
        );
      } else if (chosen.results.isEmpty) {
        return [
          _fill(
            const EmptyState(
              headline: 'NOT IN\nTHIS FILTER.',
              message: 'There are matches, but not in this category. Try '
                  '"All".',
            ),
          ),
        ];
      } else {
        slivers.addAll(
          _typeSection(
            chosen,
            capped: false,
            headerPadding: headerPadding,
            rowPadding: rowPadding,
          ),
        );
      }
    }

    return [
      ...slivers,
      ...footerSlivers,
      SliverToBoxAdapter(
        child: SizedBox(height: listBottomPadding(context).bottom),
      ),
    ];
  }

  /// The four kinds, in the order the brief's own sketch puts them.
  ///
  /// Uploads last and headed rather than folded in among the releases: they are
  /// what a service's users posted rather than what its catalogue licensed, and
  /// one popular song can carry thirty covers of itself. Mixing them into the
  /// songs above would bury the record under them, which is the argument the
  /// videos pill was added for in the first place.
  List<_TypeSection> get _typeSections => [
        _TypeSection(SearchContentType.songs, results.songs),
        _TypeSection(SearchContentType.albums, results.albums),
        _TypeSection(SearchContentType.artists, results.artists),
        _TypeSection(SearchContentType.videos, results.videos),
      ];

  List<Widget> _typeSection(
    _TypeSection section, {
    required bool capped,
    required EdgeInsets headerPadding,
    required EdgeInsets rowPadding,
  }) {
    if (section.results.isEmpty) return const [];

    final shown = capped
        ? section.results.take(_preview).toList()
        : section.results;

    return [
      SliverPadding(
        padding: headerPadding,
        sliver: SliverToBoxAdapter(
          child: SectionHeader(
            title: section.type.label,
            count: section.results.length,
            // Offered only when there is something behind it. A *See all* on a
            // section that is already showing all of it is a control that
            // reloads the same five rows.
            actionLabel:
                capped && section.results.length > shown.length ? 'See all' : null,
            onAction: () => onSeeAll(section.type),
            expressive: false,
          ),
        ),
      ),
      // The source belongs on the row here and nowhere else in this section:
      // nothing above these rows has said where they came from, and in a merged
      // list that is the fact that decides whether the song will still play in
      // an hour. `TrackListSliver` already draws it as one quiet caption line
      // beside the artist — no badge, no second mark — which is exactly what §4
      // asks for and is the same line every other list in the app uses.
      ..._run(shown, showSource: true, padding: rowPadding),
      const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl)),
    ];
  }

  List<Widget> _sourceSections({
    required EdgeInsets headerPadding,
    required EdgeInsets rowPadding,
  }) {
    return [
      for (final section in results.bySource)
        if (section.results.isNotEmpty) ...[
          SliverPadding(
            padding: headerPadding,
            // The source, in the quietest register the design has, taken
            // straight off the section rather than looked up from anything.
            // It is a note in the margin of one search, not a heading somebody
            // arrived at — which is the whole difference between one federated
            // search and one search per library.
            sliver: SliverToBoxAdapter(
              child: UtilityLabel(
                section.source.name,
                trailing: '${section.results.length}',
              ),
            ),
          ),
          // The label above this run already names the source, and it names it
          // once for the whole run rather than once per row. Repeating it under
          // every song would make the grouping look like a coincidence. The
          // *state* is not withheld with it: a result from a library that is
          // asleep still says so on its own row.
          ..._run(section.results, showSource: false, padding: rowPadding),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpace.lg)),
        ],
    ];
  }

  /// One run of recordings, as slivers.
  ///
  /// Almost always exactly one [TrackListSliver], which is the point. A
  /// recording that exists in one place is an ordinary row and gets the
  /// ordinary list; the batching only splits the run where a recording has
  /// copies somewhere else, and then only to slip one quiet line in under it.
  ///
  /// The rejected alternative was to write a row of this file's own, wrapping
  /// [MusicTrackRow] so that the extra line could be part of the row. It reads
  /// better on paper and it would have cost the heart, the swipe menu, the sync
  /// affordance, the offline dimming and the tap-that-explains-why — every one
  /// of which `TrackListSliver` already wires, and every one of which would then
  /// have had to be re-wired here and kept in step by hand. Splitting a list
  /// occasionally is cheaper than owning a second row forever.
  ///
  /// What splitting costs is honest and small: a tap plays the batch it landed
  /// in rather than the whole section, so a run containing a multi-source
  /// recording queues in two halves. On a search results list — where the queue
  /// is "these results" rather than an album somebody means to hear through —
  /// that is worth one quiet line saying the song is also on a machine in the
  /// next room.
  List<Widget> _run(
    List<ResolvedTrack> run, {
    required bool showSource,
    required EdgeInsets padding,
  }) {
    final slivers = <Widget>[];
    var batch = <Track>[];

    void flush() {
      if (batch.isEmpty) return;
      final tracks = batch;
      batch = <Track>[];
      slivers.add(
        SliverPadding(
          padding: padding,
          sliver: TrackListSliver(
            tracks: tracks,
            queueTitle: queueTitle,
            showSource: showSource,
          ),
        ),
      );
    }

    for (final resolved in run) {
      batch.add(resolved.best);
      if (!resolved.hasAlternates) continue;
      flush();
      slivers.add(
        SliverPadding(
          padding: padding,
          sliver: SliverToBoxAdapter(
            child: _AlternatesLine(
              resolved: resolved,
              queueTitle: queueTitle,
              titleDisplay: titleDisplay,
            ),
          ),
        ),
      );
    }
    flush();

    return slivers;
  }
}

/// The foot of a paged answer: the way to ask a source for its next page.
///
/// ## Why the results page has one at all
///
/// Paging is watched as well as offered — both screens wrap their scroll and
/// fetch the next page two screens before the reader reaches the bottom. This
/// is not a fallback for that watch failing. It is the answer to the case the
/// watch cannot cover: a first page that fits the screen produces no scroll at
/// all, so nothing ever reaches the end of it, and the reader is left looking
/// at five results with no way to learn there are forty more.
///
/// Nothing is drawn once the answer is exhausted. The end of a list is the end
/// of a list, and a line saying so is a line under every search somebody
/// scrolls to the bottom of.
///
/// ## Why it is a row rather than a button
///
/// What stood here was a secondary `AppButton` centred in the gutter — a
/// filled, outlined rectangle floating in the middle of a run of song rows,
/// which is the one shape on the results page that belongs to a form rather
/// than to a list. Every system list that pages answers this the same way: one
/// full-width row of tinted text, live across its whole width, that reads as
/// the last entry in the list rather than as an object sitting on top of it.
///
/// The accent is spent here on the same argument `SourceActionRow` and the
/// hidden-library *Show* already spend it on — this is the one control in a
/// page of results that *adds* something rather than describing what is
/// already there. Everything else in the run stays ink.
///
/// Written once and drawn by both search screens. It was two copies of the same
/// twenty lines, one of which carried the reasoning above and the other a
/// comment pointing at it.
class LoadMoreFooter extends StatelessWidget {
  const LoadMoreFooter({
    required this.busy,
    required this.onPressed,
    super.key,
  });

  /// Whether the next page is already on its way. The control becomes the
  /// spinner rather than sitting disabled beside one — there is nothing to
  /// press while it is running, and a greyed-out copy of the word would be a
  /// second thing to read.
  final bool busy;

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (busy) {
      return const SizedBox(
        height: AppSizes.minTouchTarget,
        child: Center(child: AdaptiveSpinner(size: 18)),
      );
    }

    return Semantics(
      button: true,
      label: 'Load more results',
      excludeSemantics: true,
      child: Pressable(
        onTap: onPressed,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Center(
            child: Text(
              'Load more',
              style: AppType.control.copyWith(color: context.music.accent),
            ),
          ),
        ),
      ),
    );
  }
}

/// One kind of result and everything of that kind that came back.
class _TypeSection {
  const _TypeSection(this.type, this.results);

  final SearchContentType type;
  final List<ResolvedTrack> results;
}

/// Where else this recording is, for the one row in a hundred that is in more
/// than one place.
///
/// The same song can sit on this phone, on a computer upstairs and behind three
/// different services, and the search used to show all five as five unrelated
/// songs — which is both noise and a lie, because choosing between them is a
/// choice about *where to play from* and not about which song to play. The
/// merging is [ResolvedTrack]'s; what is left for the interface is to admit
/// that the merge happened, and to let somebody undo it for one play when they
/// have a reason to.
///
/// Drawn as a caption rather than a row of chips, and it names the places
/// rather than counting them. "Also on 2 other sources" is a number somebody
/// has to tap to understand; "Also on Sean's PC · SoundCloud" is the answer
/// itself, and in the common case — two holders — it is shorter than the
/// sentence describing it.
class _AlternatesLine extends StatelessWidget {
  const _AlternatesLine({
    required this.resolved,
    required this.queueTitle,
    required this.titleDisplay,
  });

  final ResolvedTrack resolved;
  final String queueTitle;
  final TitleDisplay titleDisplay;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    // The first source is the one the row above is already playing from, so the
    // line names the rest. Leading with "Also on" rather than "Available from"
    // for that reason: the row is not unavailable, and a line that opens by
    // listing where a song *is* reads, directly under a playable row, as though
    // the row itself were not.
    final others = resolved.sources.skip(1).map((source) => source.name);
    if (others.isEmpty) return const SizedBox.shrink();

    return Semantics(
      button: true,
      label: 'Also on ${others.join(', ')}. Choose where to play from.',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => _choose(context),
        behavior: HitTestBehavior.opaque,
        child: Padding(
          // Optical, not systematic: the indent lines the caption up with the
          // title of the row above it rather than with the row's artwork, so it
          // reads as a footnote to that song instead of as a new list item.
          padding: const EdgeInsets.only(
            left: AppSizes.rowArtwork + AppSpace.sm + AppSpace.xs,
            right: AppSpace.xs,
            bottom: AppSpace.xs,
          ),
          child: Text(
            'Also on ${others.join(' · ')}',
            style: AppType.caption.copyWith(color: music.textDisabled),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }

  /// Offers every copy, and plays the one that is chosen.
  ///
  /// [showAdaptiveMenu] rather than a picker of this file's own: it is the
  /// app's existing answer to "a short list of things to do", and it is an
  /// action sheet on iOS and a bottom sheet on Android without this file having
  /// to know which it is on.
  ///
  /// A source that cannot answer right now is still listed, with the reason
  /// underneath it. Hiding it would leave somebody who knows the song is on
  /// their desktop wondering why the app disagrees; naming the state answers
  /// that in the place they went looking.
  Future<void> _choose(BuildContext context) async {
    final copies = resolved.allCopies;
    final sources = resolved.sources;
    final pairs = <({SearchSource source, Track track})>[
      for (var i = 0; i < sources.length && i < copies.length; i++)
        (source: sources[i], track: copies[i]),
    ];
    if (pairs.isEmpty) return;

    await showAdaptiveMenu(
      context,
      title: displayTitle(resolved.best, titleDisplay),
      message: 'This is on more than one source. Choose where to play it from.',
      actions: [
        for (final pair in pairs)
          AdaptiveAction(
            label: pair.source.name,
            subtitle: pair.source.availability.canAnswer
                ? null
                : pair.source.availability.label,
            onPressed: () => playAndShow(
              context,
              [pair.track],
              queueTitle: queueTitle,
            ),
          ),
      ],
    );
  }
}
