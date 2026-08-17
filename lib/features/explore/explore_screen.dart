import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/models/collections.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/services/library_store.dart';
import '../../core/services/source_grouping.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';
import '../settings/plugins_settings_screen.dart' show importPlugin;
import 'libraries_screen.dart';

/// Where somebody comes to find music, in the hope of growing what is theirs.
///
/// Explore used to answer *what can I reach right now*, and drew itself as an
/// inventory: every paired computer and every plugin got a permanent row
/// above the music itself. That does not scale — a library with ten plugins
/// installed would have ten rows of infrastructure before the first song —
/// and it also answered the wrong question. Nobody opens a tab called Explore
/// to audit their sources; they open it to find something.
///
/// So sources now get one line — see `_LibrariesSummaryRow` below, which opens
/// [LibrariesScreen] — and the rest of the screen is spent on music: search,
/// a way to add a new source, and shelves of things to listen to. Some of
/// those shelves are this phone's own (recently added, artists, genres);
/// others are a plugin's own published chart, fetched through
/// [PluginCatalog.browse] — a fact the *plugin* already publishes rather than
/// anything this app computes about a person, which is what keeps this
/// screen free of the algorithmic-recommendation kind of "discovery". A
/// library is a library whether it is a computer, a friend's shelf or a
/// plugin's catalogue, so every one of those shelves is generated from
/// whichever libraries happen to be installed — nothing here is written
/// about a particular plugin by name.
///
/// ## Why the search here is not the desktop's Search screen
///
/// The desktop's Search destination searches one library, because a computer
/// only has one. A phone can be holding thirty-seven songs of its own while
/// reaching two thousand more across two machines, and the honest way to search
/// that is as *one* set of results with the source kept as a quiet subheading —
/// never as a separate search per library, which would make the reader do the
/// merging the app is supposed to do for them. Albums and artists legitimately
/// span libraries (half a discography here, half there) so they stay ungrouped
/// at the top; songs carry an origin, so they group under it.
///
/// The typing behaviour — the 160ms settle, the recents on disk, the filter row
/// — is deliberately the same as the desktop's, because it is the same act.
/// What differs is only what the results are grouped by, which is why this is a
/// screen of its own rather than a flag on that one.
class ExploreScreen extends StatefulWidget {
  const ExploreScreen({super.key});

  @override
  State<ExploreScreen> createState() => _ExploreScreenState();
}

/// Which kind of result the reader wants to see.
///
/// The desktop's own search has a filter of the same name and shape, minus
/// [videos] — it does not draw the uploads section at all, so a chip for it
/// there would select an empty screen. That is a real gap and it is not this
/// change's to close: a plugin's uploads are as invisible on the computer now
/// as they were before, which is a separate piece of work with its own layout
/// questions.
enum _Filter {
  all('All'),
  songs('Songs'),

  /// Uploads, on their own.
  ///
  /// **This reverses an earlier decision, and the earlier one was wrong about
  /// what people search for.** Videos used to appear under the songs filter,
  /// on the reasoning that a video result *is* a song somebody is looking for —
  /// only the provenance differs — and that a chip of its own would make
  /// finding a remix something you had to know to ask for.
  ///
  /// What that missed is the direction people actually come at it from. The
  /// reason to search a service rather than the music already on the phone is
  /// very often the thing the catalogue does not have: the type beat, the
  /// unreleased track, the demo, the live rip. Every one of those is an upload,
  /// and folding them in under "Songs" meant the only way to see them was to
  /// scroll past every licensed release that matched first — with no way to say
  /// "not those, the other ones", which is the whole of what somebody means
  /// when they go looking for a beat.
  ///
  /// It stays in "All" as well, so nothing has to be asked for to be found.
  videos('Videos'),
  albums('Albums'),
  artists('Artists');

  const _Filter(this.label);
  final String label;
}

class _ExploreScreenState extends State<ExploreScreen> {
  static const _maxRecents = 8;

  /// Long enough to skip the intermediate queries of an ordinary typing burst,
  /// short enough that the results still feel like they are keeping up.
  static const _settle = Duration(milliseconds: 160);

  /// How many genres get a row. A library with fifty one-off tags on ripped
  /// files should not produce fifty rows — this section is for the handful of
  /// words that actually describe the collection.
  static const _maxGenres = 12;

  final _controller = TextEditingController();
  final _focus = FocusNode();

  Timer? _pending;
  String _query = '';
  _Filter _filter = _Filter.all;

  /// Which library the results are narrowed to. Persists across searches for
  /// the same reason [_filter] does, and defaults to [_Source.all] so nobody
  /// who never touches this control sees anything different from before it
  /// existed.
  _Source _source = _Source.all;
  List<String> _recents = const [];

  /// Which shelf the browse view's chip row has narrowed to. Persists across
  /// searches for the same reason [_filter] does — there is no moment where
  /// resetting it would read as anything but losing somebody's place.
  _BrowseSection _browseSection = _BrowseSection.all;

  /// Plugins this screen has already asked to browse itself, so a rebuild
  /// triggered by an unrelated notification does not ask again.
  /// [PluginCatalog.browse] is idempotent per session on its own, but a set
  /// checked here means the second and every later call never happens at all
  /// rather than happening and being a cheap no-op.
  final Set<String> _pluginsBrowsed = {};

  // The last search and what produced it.
  //
  // `search` walks every track, album and artist the library is showing, and
  // without this it would run on every build — which on this screen means on
  // every keystroke, every filter tap and every notification from the sync.
  // It now runs when the query changes or the library is reloaded.
  SearchResults? _results;
  String? _resultsFor;
  List<Track>? _resultsFrom;

  // The genre facets, held between builds for the same reason: computing them
  // is a pass over every song, and this screen rebuilds whenever a computer
  // wakes up or a download lands.
  List<Track>? _genresFrom;
  List<({String label, int count})> _genres = const [];

  // What the plugins are doing about the current query.
  //
  // Their *results* are deliberately not held here. A plugin's tracks go into
  // the library, so the search below finds them the same way it finds anything
  // else — which is the whole point of treating a plugin as a library and is
  // what keeps this screen from having to merge two result sets and rank the
  // join. What is left is the part the merged list cannot tell you by looking
  // at it: whether anybody is still answering, and whether what arrived is all
  // there was.
  String? _askedPlugins;
  bool _pluginsAnswering = false;
  List<PluginFailure> _pluginFailures = const [];
  bool _pluginsPartial = false;

  @override
  void initState() {
    super.initState();
    _recents = _loadRecents();
    // Recents are shown while the field is focused and empty, so the screen has
    // to hear about focus as well as about typing.
    _focus.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _pending?.cancel();
    _focus.removeListener(_onFocusChanged);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  AppDatabase get _db => context.read<AppDatabase>();

  List<String> _loadRecents() {
    final raw = _db.getSetting(SettingKeys.recentSearches) ?? '';
    return raw.split('\n').where((line) => line.trim().isNotEmpty).toList();
  }

  /// Remembers a search once it has actually been used, so the list is of
  /// things the reader looked for — not of every prefix they typed on the way.
  void _remember(String query) {
    final term = query.trim();
    if (term.isEmpty) return;

    final updated = [
      term,
      ..._recents.where((r) => r.toLowerCase() != term.toLowerCase()),
    ].take(_maxRecents).toList();

    setState(() => _recents = updated);
    _db.setSetting(SettingKeys.recentSearches, updated.join('\n'));
  }

  void _clearRecents() {
    setState(() => _recents = const []);
    _db.deleteSetting(SettingKeys.recentSearches);
  }

  /// Typing. Held for a moment before it becomes a query.
  ///
  /// Clearing the field is not held: emptying a search box is a request to see
  /// the screen you started on, and waiting for it feels like a stall.
  void _onChanged(String value) {
    _pending?.cancel();
    if (value.trim().isEmpty) {
      _setQuery(value);
      return;
    }
    _pending = Timer(_settle, () {
      if (!mounted || _query == value) return;
      _setQuery(value);
    });
  }

  /// A term chosen from the recents list — deliberate, so it runs immediately.
  void _runSearch(String term) {
    _pending?.cancel();
    _controller.text = term;
    _controller.selection = TextSelection.collapsed(
      offset: _controller.text.length,
    );
    _setQuery(term);
    _remember(term);
  }

  void _submit(String value) {
    _pending?.cancel();
    _setQuery(value);
    _remember(value);
  }

  /// The one place the query moves, so the plugins are asked exactly once per
  /// settled search rather than once per rebuild.
  void _setQuery(String value) {
    setState(() => _query = value);
    _askPlugins(value);
  }

  /// Asks every installed plugin about [value], and lets the answer arrive
  /// through the library.
  ///
  /// Nothing here merges results. The catalogue writes what it finds into the
  /// track table, [LibraryStore] notifies, the selector in [build] sees a new
  /// list and the ordinary search re-runs over it — so plugin songs are ranked
  /// beside local ones by the same code, group under their source by the same
  /// method, and carry the same rows with the same hearts. A screen that
  /// stitched two result sets together would have had to reproduce every one
  /// of those.
  Future<void> _askPlugins(String value) async {
    final term = value.trim();
    if (term.isEmpty) {
      setState(() {
        _askedPlugins = null;
        _pluginsAnswering = false;
        _pluginFailures = const [];
        _pluginsPartial = false;
      });
      return;
    }
    if (_askedPlugins == term) return;

    final catalog = context.read<PluginCatalog>();
    setState(() {
      _askedPlugins = term;
      _pluginsAnswering = true;
      _pluginFailures = const [];
      _pluginsPartial = false;
    });

    final outcome = await catalog.search(term);

    // The query moved on while they were answering. Their results are already
    // in the library either way — they are worth having — but this screen's
    // "still looking" line and its failures belong to whatever is being typed
    // now.
    if (!mounted || _askedPlugins != term) return;
    setState(() {
      _pluginsAnswering = false;
      _pluginFailures = outcome.failures;
      _pluginsPartial = outcome.partial;
    });
  }

  SearchResults _search(List<Track> source) {
    final cached = _results;
    if (cached != null &&
        _resultsFor == _query &&
        identical(_resultsFrom, source)) {
      return cached;
    }

    final computed = context.read<LibraryStore>().search(_query);
    _results = computed;
    _resultsFor = _query;
    _resultsFrom = source;
    return computed;
  }

  List<({String label, int count})> _genresOf(List<Track> tracks) {
    if (identical(_genresFrom, tracks)) return _genres;

    final counts = <String, int>{};
    final display = <String, String>{};
    for (final track in tracks) {
      final raw = track.genre?.trim();
      if (raw == null || raw.isEmpty) continue;
      final key = raw.toLowerCase();
      counts[key] = (counts[key] ?? 0) + 1;
      display.putIfAbsent(key, () => raw);
    }

    final ranked = counts.keys.toList()
      ..sort((a, b) {
        final byCount = counts[b]!.compareTo(counts[a]!);
        return byCount != 0 ? byCount : display[a]!.compareTo(display[b]!);
      });

    _genresFrom = tracks;
    _genres = [
      for (final key in ranked.take(_maxGenres))
        (label: display[key]!, count: counts[key]!),
    ];
    return _genres;
  }

  /// Asks every plugin in [plugins] to publish its catalogue, once each.
  ///
  /// This is what turns a plugin's popular chart into something somebody
  /// stumbles onto rather than something they have to already know to go
  /// looking for: [LibraryDetailScreen] made the same call, but only once
  /// somebody had opened that one plugin's own page. Fired here instead, the
  /// moment a plugin's library appears in Explore is the moment its shelf
  /// starts filling in.
  void _ensurePluginsBrowsed(
    List<MusicLibrary> plugins,
    PluginCatalog catalog,
  ) {
    for (final library in plugins) {
      final pluginId = library.pluginId;
      // `Set.add` answers false for something already in it, which is exactly
      // the "have I asked this one before" check this wants — one call
      // standing in for a lookup and a write.
      if (pluginId == null || !_pluginsBrowsed.add(pluginId)) continue;
      unawaited(catalog.browse(pluginId));
    }
  }

  @override
  Widget build(BuildContext context) {
    // A signature rather than the list itself, and subscribed for the
    // comparison rather than for the value — which is why it goes nowhere.
    //
    // `MobileController.libraries` composes a fresh list on every call, so it
    // compares unequal to its own previous answer, and a selector returning it
    // would rebuild this screen on every notification the sync makes — several
    // a second during a transfer. What the rows actually draw is the name, the
    // size and the link state, so those are what is watched, and the list
    // itself is read once afterwards.
    //
    // Read off the registry rather than off the composed libraries, and that
    // second half matters as much as the first: `select` re-runs its selector
    // on every notification in order to compare, so a cheap return type buys
    // nothing if the body is expensive — and composing a `MusicLibrary` for a
    // library that has not yet said how big it is counts its songs out of the
    // whole track table. Here the same five facts come straight off the devices
    // table and the link map, which is a handful of field reads.
    //
    // The one thing that costs: a library whose size is being counted from the
    // mirror rather than taken from what it said grows without this signature
    // moving. That case is covered by the track-list selector below — the count
    // can only change when tracks arrive, and tracks arriving re-derives the
    // store's list.
    final _ = context.select<MobileController, String>(
      (mobile) => [
        // This phone, whose name and reachability never move and whose size is
        // a cached count rather than a walk.
        '${mobile.thisDeviceLibrary.trackCount}',
        for (final device in mobile.devices)
          // `hidden` is in here for the same reason `link` is: it decides
          // which side of the list a row is drawn on, and it is the one field
          // of the five that this screen itself changes. Left out, hiding a
          // library would write the flag, re-derive the listings and leave the
          // row it was invoked from sitting exactly where it was.
          '${device.id}/${device.name}/${device.trackCount}/'
              '${mobile.linkFor(device.id).name}/${device.grant.hasExpired()}/'
              '${device.hidden}',
      ].join('|'),
    );
    // The plugins, watched separately from the computers.
    //
    // They are libraries in the same list — `MobileController.libraries`
    // appends them — but nothing about them appears in the signature above, so
    // a notification saying a plugin had started was compared against a string
    // that could not have changed and was discarded. The library it publishes
    // then did not appear until a computer connected or somebody typed a
    // search, both of which move a signature that *is* watched. That is why it
    // looked like a rendering problem: the data was right and nothing asked to
    // see it.
    context.select<PluginCatalog, String>(
      (catalog) => catalog.librariesSignature,
    );

    // Read, not watched: the subscription above is what decides when this
    // rebuilds, and everything below is derived from the same controller in
    // the same frame.
    final mobile = context.read<MobileController>();
    final catalog = context.read<PluginCatalog>();

    // The track list is the cheapest honest signal that the library changed.
    // `registerPlay` leaves it identical, so playing a result does not re-run
    // the search that found it, and does not recompute the genres either.
    final source = context.select<LibraryStore, List<Track>>((s) => s.tracks);

    final hasQuery = _query.trim().isNotEmpty;
    final results = hasQuery ? _search(source) : const SearchResults.empty();
    final showRecents = !hasQuery && _focus.hasFocus && _recents.isNotEmpty;
    final gutter = Layout.gutter(Layout.of(context));

    // Composed once and then split, rather than asked for three times.
    // `MobileController.libraries` builds a fresh [MusicLibrary] per pairing on
    // every call, and for a library that has not yet said how big it is that
    // composition counts its songs out of the whole track table — so asking
    // `visibleLibraries`, then `hiddenLibraries`, then `libraries` again inside
    // [_groupBySource] was three walks of the same ground per build, on the one
    // screen in the app that rebuilds on every keystroke.
    //
    // Reading it once is also what keeps the frame honest: the rows, the muted
    // group under them and the sentence that explains why the figures moved are
    // all describing one moment rather than three.
    final libraries = mobile.libraries;
    final visible = <MusicLibrary>[];
    final hidden = <MusicLibrary>[];
    for (final library in libraries) {
      (library.hidden ? hidden : visible).add(library);
    }

    // Every plugin library whose catalogue can become a discovery shelf below
    // — entirely data-driven over whatever is installed and enabled, so this
    // file never has to know a plugin's name to offer its chart. Hidden
    // plugins are left out: hiding a library already means "keep its songs
    // out of the lists I browse", and a discovery shelf is one of those
    // lists. Newest connection first, so the plugin somebody just added is
    // the one they see something new from.
    final browsablePlugins =
        [
          for (final library in visible)
            if (library.isPluginLibrary && catalog.canBrowse(library.pluginId!))
              library,
        ]..sort(
          (a, b) => (b.addedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
              .compareTo(a.addedAt ?? DateTime.fromMillisecondsSinceEpoch(0)),
        );
    // Deferred to the end of the frame rather than called straight from
    // build: `PluginCatalog.browse` notifies synchronously the moment it is
    // called (async functions run to their first `await` immediately), and
    // this widget is one of that notifier's own listeners — calling it mid
    // build would be asking Provider to rebuild something that is still in
    // the middle of building.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _ensurePluginsBrowsed(browsablePlugins, catalog),
    );

    // Every song this search matched, sorted into the library it came from —
    // computed once here rather than inside `_Results`, because the source
    // filter's own chip row needs the same buckets to know which libraries
    // are worth offering a chip for.
    final trackGroups = hasQuery && !results.isEmpty
        ? groupTracksBySource(results.tracks, mobile, libraries)
        : const <SourceGroup>[];

    // Every library actually represented among the current results — songs
    // and video uploads both carry an origin (see [sourceIdFor]); albums and
    // artists do not (see this class's own doc comment on why they stay
    // ungrouped), so they are not consulted here and instead narrow by
    // whether any of their own tracks match a chosen source. Built from the
    // current search rather than from every library that merely has synced
    // music somewhere, the way the desktop's own chip row is — a phone can
    // be reaching a dozen libraries at once, and a chip for the eleven this
    // query found nothing in would be exactly the noise a filter that cannot
    // narrow anything already is.
    final videoGroups = hasQuery && !results.isEmpty
        ? groupTracksBySource(results.videos, mobile, libraries)
        : const <SourceGroup>[];
    final sourceOrder = {
      for (var i = 0; i < libraries.length; i++) libraries[i].id: i,
    };
    final sourceLabels = <String, String>{
      for (final group in trackGroups) group.id: group.label,
      for (final group in videoGroups) group.id: group.label,
    };
    final sourceIds = sourceLabels.keys.toList()
      ..sort(
        (a, b) => (sourceOrder[a] ?? libraries.length).compareTo(
          sourceOrder[b] ?? libraries.length,
        ),
      );
    final sources = [
      for (final id in sourceIds) _Source(id, sourceLabels[id]!),
    ];
    // No point offering a source filter that cannot narrow anything: with one
    // source or none, every chip beside "All" would draw the identical list.
    final showSourceFilter = sources.length > 1;

    // Assembled here rather than in the empty state, which would otherwise be
    // four nested conditionals deep in a widget tree.
    final noMatches =
        'Nothing you can reach right now matches '
        '"${_query.trim()}".';
    final noMatchesMessage = hidden.isEmpty
        ? noMatches
        : '$noMatches ${_hiddenSentence(hidden.length, what: 'searched')}';

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              AppSpace.lg,
              gutter,
              AppSpace.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Explore', style: AppType.heading),
                const SizedBox(height: AppSpace.md),
                AppSearchField(
                  controller: _controller,
                  focusNode: _focus,
                  // Every library at once, which is what the field does — so
                  // the placeholder says "your music" rather than naming a
                  // machine.
                  hint: 'Search your music',
                  onChanged: _onChanged,
                  onSubmitted: _submit,
                ),
              ],
            ),
          ),
          if (hasQuery && !results.isEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
              child: _FilterBar(
                selected: _filter,
                onSelect: (next) => setState(() => _filter = next),
              ),
            ),
          if (hasQuery && !results.isEmpty && showSourceFilter)
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
              child: _ChipBar<_Source>(
                items: [_Source.all, ...sources],
                labelOf: (candidate) => candidate.label,
                selected: _source,
                onSelect: (next) => setState(() => _source = next),
              ),
            ),
          if (hasQuery &&
              (_pluginsAnswering ||
                  _pluginFailures.isNotEmpty ||
                  _pluginsPartial))
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
              child: _PluginSearchNote(
                answering: _pluginsAnswering,
                failures: _pluginFailures,
                partial: _pluginsPartial,
              ),
            ),
          Expanded(
            child: hasQuery
                ? (results.isEmpty
                      // Nothing found *yet*. A search box that says "NO MATCHES"
                      // while a service is still being asked is telling somebody
                      // their query failed a second before it succeeds, and the
                      // headline is set at display scale — it is the loudest
                      // thing this screen ever says. The note above already
                      // reports who is still answering, so this state simply
                      // waits rather than adding a second spinner to look at.
                      ? (_pluginsAnswering
                            ? const SizedBox.shrink()
                            : EmptyState(
                                headline: 'NO\nMATCHES.',
                                // A search that came up empty while a library is
                                // hidden has two possible explanations and the
                                // screen knows which ones apply, so it says the
                                // second one out loud. Offered only here and not
                                // under every search: a result set with matches in
                                // it is not being explained by anything.
                                message: noMatchesMessage,
                                actionLabel: hidden.isEmpty
                                    ? null
                                    : hidden.length == 1
                                    ? 'Show ${hidden.single.name}'
                                    : 'Show hidden libraries',
                                onAction: hidden.isEmpty
                                    ? null
                                    : () => _showAll(hidden, mobile),
                              ))
                      : _Results(
                          results: results,
                          filter: _filter,
                          source: _source,
                          mobile: mobile,
                          groups: trackGroups,
                          // Selected rather than watched: the catalogue notifies
                          // for a dozen reasons and only these two are drawn.
                          loadingMore: context.select<PluginCatalog, bool>(
                            (catalog) => catalog.isSearchingMore,
                          ),
                          hasMore: context.select<PluginCatalog, bool>(
                            (catalog) => catalog.hasMoreResults,
                          ),
                          onLoadMore: () => unawaited(
                            context.read<PluginCatalog>().searchMore(),
                          ),
                        ))
                : showRecents
                ? _RecentSearches(
                    recents: _recents,
                    onSelect: _runSearch,
                    onClear: _clearRecents,
                  )
                : _Browse(
                    // Passed rather than read again inside, so that the one
                    // frame this screen builds describes one consistent
                    // moment.
                    reachableLibraryCount: mobile.reachableLibraryCount,
                    hiddenCount: hidden.length,
                    genres: _genresOf(source),
                    browsablePlugins: browsablePlugins,
                    section: _browseSection,
                    onSelectSection: (next) =>
                        setState(() => _browseSection = next),
                  ),
          ),
        ],
      ),
    );
  }

  /// The one clause that explains a thin result set, when hiding is what made
  /// it thin.
  ///
  /// Written as a statement of fact rather than as an apology: nothing has
  /// failed, somebody tidied a shelf away and the search honoured it. The
  /// libraries themselves are still connected and their songs still play — the
  /// only thing that changed is what this box is willing to look through.
  /// [what] finishes the clause, because the same fact has to land in two
  /// different places: a search that found nothing, and a browse view with no
  /// shelves on it. "Not searched" would be a lie on the second and "not
  /// listed" a half-truth on the first.
  static String _hiddenSentence(int count, {required String what}) =>
      '${pluralize(count, 'library', 'libraries')} '
      '${count == 1 ? 'is' : 'are'} hidden, so '
      '${count == 1 ? 'its' : 'their'} songs are not $what.';

  /// Puts every hidden library back at once.
  ///
  /// Offered only from the two places somebody has just been shown an empty
  /// list — one tap to undo the thing that emptied it. Hiding one at a time is
  /// deliberate; unhiding all of them is not the same asymmetry it looks like,
  /// because this direction only ever adds music back.
  Future<void> _showAll(
    List<MusicLibrary> hidden,
    MobileController mobile,
  ) async {
    if (hidden.isEmpty) return;
    Haptics.toggle();
    for (final library in hidden) {
      await mobile.setLibraryHidden(library.id, false);
    }
    if (!mounted) return;
    showAppMessage(
      context,
      hidden.length == 1
          ? '${hidden.single.name} is back in your lists.'
          : '${pluralize(hidden.length, 'library', 'libraries')} back in your '
                'lists.',
    );
  }
}

/// What the sources out on the internet are doing, while and after they are
/// asked.
///
/// One quiet line above the results rather than a state of its own, and that
/// is the whole design of it. Local music is already on screen the instant
/// somebody stops typing; a service takes a round trip. A screen that waited
/// for the slowest source before showing anything would make the fast half
/// feel as slow as the slow half, and one that said nothing would leave
/// somebody reading a short list wondering whether it was the whole answer.
///
/// The failure wording names the source. "Something went wrong" is not
/// something anybody can act on, and the action here is real and specific:
/// whether to wait, retry, or go and look at the plugin.
class _PluginSearchNote extends StatelessWidget {
  const _PluginSearchNote({
    required this.answering,
    required this.failures,
    required this.partial,
  });

  final bool answering;
  final List<PluginFailure> failures;

  /// Whether what came back was less than there was, without anything having
  /// failed outright — a service that answered from two of its three indexes,
  /// or truncated on its own deadline. The SDK carries it as a flag precisely
  /// so the host does not have to present a short list as a complete one.
  final bool partial;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    if (answering) {
      return Row(
        children: [
          const AdaptiveSpinner(size: 12),
          const SizedBox(width: AppSpace.xs),
          Expanded(
            child: Text(
              'Searching your other libraries…',
              style: AppType.caption.copyWith(color: music.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );
    }

    final message = failures.isEmpty
        ? 'Some results may be missing.'
        : failures.map((f) => '${f.pluginName}: ${f.message}').join(' ');

    return Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: AppType.caption.copyWith(color: music.textDisabled),
      ),
    );
  }
}

/// Narrows the result types, the way music apps narrow a search.
///
/// A thin wrapper over [_ChipBar] — the two share every pixel of the pill
/// itself, and only differ in what they are a row of.
class _FilterBar extends StatelessWidget {
  const _FilterBar({required this.selected, required this.onSelect});

  final _Filter selected;
  final ValueChanged<_Filter> onSelect;

  @override
  Widget build(BuildContext context) {
    return _ChipBar<_Filter>(
      items: _Filter.values,
      labelOf: (filter) => filter.label,
      selected: selected,
      onSelect: onSelect,
    );
  }
}

/// A horizontal row of pills, exactly one of which is selected.
///
/// Generic over what the pills are a row *of* — [_FilterBar] narrows search
/// results by type, [_Browse]'s own chip row narrows the browse view by
/// shelf — because the two are the same control wearing two different sets
/// of words: a raised surface and a step up in type contrast for the
/// selected one, never the accent, which this design reserves for "this is
/// the live thing" rather than for a filter (§8).
class _ChipBar<T> extends StatelessWidget {
  const _ChipBar({
    required this.items,
    required this.labelOf,
    required this.selected,
    required this.onSelect,
  });

  final List<T> items;
  final String Function(T item) labelOf;
  final T selected;
  final ValueChanged<T> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      // The full touch minimum. This row only exists on the phone, and a 32pt
      // pill is exactly the size of target a thumb misses.
      height: AppSizes.minTouchTarget,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpace.xs),
        itemBuilder: (context, index) {
          final item = items[index];
          final active = item == selected;
          final music = context.music;
          final label = labelOf(item);

          return Semantics(
            button: true,
            selected: active,
            label: label,
            excludeSemantics: true,
            child: GestureDetector(
              onTap: () => onSelect(item),
              behavior: HitTestBehavior.opaque,
              child: AnimatedContainer(
                duration: AppMotion.of(context, AppMotion.fast),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
                decoration: BoxDecoration(
                  color: active ? music.surfaceRaised : const Color(0x00000000),
                  borderRadius: AppRadii.allPill,
                  border: Border.all(
                    color: active ? music.dividerStrong : music.divider,
                  ),
                ),
                child: Text(
                  label,
                  style: AppType.control.copyWith(
                    color: active ? music.textPrimary : music.textSecondary,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Which library a search result came from: this phone, one paired computer,
/// or one plugin — every library [LibraryStore.search] can currently draw
/// from.
///
/// Value type rather than an enum, the same choice [_BrowseSection] makes and
/// for the same reason: a computer or plugin chip carries data — which
/// library — that an enum's fixed set of constants cannot hold. Equality is
/// by [key] alone, matched against [sourceIdFor] — the identical identity
/// [groupTracksBySource]'s own subheadings already bucket tracks by, so a
/// chip and the heading over the songs it selects can never disagree about
/// whose music something is.
///
/// The desktop's own `_Source` only ever chooses between "this computer" and
/// a plugin, because a computer has no paired devices of its own to sort
/// among. A phone can be reaching several computers and several plugins at
/// once, so this one is keyed by library id rather than by a `pluginId ==
/// null` check — the richer question this screen actually has to answer.
class _Source {
  const _Source(this.key, this.label);

  static const all = _Source('all', 'All');

  final String key;
  final String label;

  /// Whether [track] belongs to this source. [all] matches everything, which
  /// is what makes not touching the chip row behave exactly as it always has.
  bool matches(Track track, MobileController mobile) =>
      key == all.key || sourceIdFor(track, mobile) == key;

  @override
  bool operator ==(Object other) => other is _Source && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// One chip in the browse view's own selector: everything, one of the
/// built-in shelves, or one plugin's own catalogue.
///
/// A value type rather than an enum because the plugin case carries data —
/// which library it is — that an enum's fixed set of constants cannot hold.
/// Equality is by [key] alone, which is what lets a plugin chip rebuilt from a
/// fresh [MusicLibrary] snapshot — a new instance every frame, same id —
/// still compare equal to whichever chip is already selected.
class _BrowseSection {
  const _BrowseSection(this.key, {this.library});

  factory _BrowseSection.plugin(MusicLibrary library) =>
      _BrowseSection('plugin:${library.id}', library: library);

  final String key;

  /// Set only when this chip is a plugin's — the library it narrows the view
  /// down to.
  final MusicLibrary? library;

  static const all = _BrowseSection('all');
  static const recent = _BrowseSection('recent');
  static const artists = _BrowseSection('artists');
  static const genres = _BrowseSection('genres');

  String label() => switch (key) {
    'all' => 'All',
    'recent' => 'Recently added',
    'artists' => 'Artists',
    'genres' => 'Genres',
    _ => library!.name,
  };

  @override
  bool operator ==(Object other) => other is _BrowseSection && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

/// What Explore shows when nothing has been typed: a way to see and add
/// sources, then the music itself.
///
/// Deliberately one scroll view rather than a screen of panels, the same as
/// it always was — but the panel this used to spend most of its height on,
/// the list of every library, is now the one-line [_LibrariesSummaryRow]
/// below. What replaced that height is music: this phone's own shelves plus
/// one shelf per plugin that publishes a catalogue, entirely data-driven —
/// nothing here is written about a particular plugin by name, so the shape of
/// this screen does not change whether none are installed or several are.
class _Browse extends StatelessWidget {
  const _Browse({
    required this.reachableLibraryCount,
    required this.hiddenCount,
    required this.genres,
    required this.browsablePlugins,
    required this.section,
    required this.onSelectSection,
  });

  /// How many libraries are answering, this phone included. Counted by the
  /// controller rather than assembled here, so that the libraries screen's own
  /// figure and this one cannot disagree about one moment.
  final int reachableLibraryCount;

  /// How many libraries somebody has tidied out of the way. Only used to
  /// explain a thin set of shelves — the libraries themselves live on
  /// [LibrariesScreen] now.
  final int hiddenCount;

  final List<({String label, int count})> genres;

  /// Every plugin library whose catalogue can be offered as a shelf, newest
  /// connection first. Composed once by [_ExploreScreenState] rather than
  /// asked for here, for the same reason [MobileController.libraries] always
  /// has been: composing it is the expensive part.
  final List<MusicLibrary> browsablePlugins;

  /// Which chip is selected.
  final _BrowseSection section;
  final ValueChanged<_BrowseSection> onSelectSection;

  /// Why the shelves below might have nothing on them, in the same words the
  /// search's own empty state uses.
  String get _hiddenNote =>
      _ExploreScreenState._hiddenSentence(hiddenCount, what: 'listed here');

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));
    final headerPadding = EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs);
    final rowPadding = EdgeInsets.symmetric(horizontal: gutter - AppSpace.xs);

    // Both are cached lists inside the store, replaced only when the library is
    // re-derived — so selecting them means these shelves rebuild when their own
    // contents change and not once per song played.
    final recent = context.select<LibraryStore, List<Album>>(
      (store) => store.recentlyAddedAlbums,
    );
    final artists = context.select<LibraryStore, List<Artist>>(
      (store) => store.artists,
    );
    // The full album list, only for the plugin shelves below — [recent] is a
    // capped, pre-sorted twenty and cannot answer "everything from this one
    // plugin".
    final albums = context.select<LibraryStore, List<Album>>(
      (store) => store.albums,
    );

    // Composed once and then indexed by id, rather than filtered afresh for
    // the count, the shelf and the "is there anything here" check each shelf
    // below makes.
    final pluginAlbums = {
      for (final library in browsablePlugins)
        library.id: albums
            .where(
              (album) => album.tracks.any(
                (track) => track.originDeviceId == library.id,
              ),
            )
            .toList(),
    };

    final showsAll = section == _BrowseSection.all;
    bool shows(_BrowseSection candidate) => showsAll || section == candidate;

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: rowPadding,
          sliver: SliverToBoxAdapter(
            child: _LibrariesSummaryRow(reachableCount: reachableLibraryCount),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs),
          sliver: const SliverToBoxAdapter(
            child: UtilityLabel('Find more music'),
          ),
        ),
        SliverPadding(
          padding: rowPadding,
          sliver: SliverToBoxAdapter(
            child: Column(
              children: [
                SourceActionRow(
                  icon: Icons.add_rounded,
                  label: 'Connect a computer',
                  onTap: () => AppNavigator.openPairing(context),
                ),
                SourceActionRow(
                  icon: Icons.extension_rounded,
                  label: 'Import a plugin…',
                  onTap: () => importPlugin(context),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, AppSpace.md, gutter, 0),
          sliver: SliverToBoxAdapter(
            child: _ChipBar<_BrowseSection>(
              items: [
                _BrowseSection.all,
                _BrowseSection.recent,
                _BrowseSection.artists,
                _BrowseSection.genres,
                for (final library in browsablePlugins)
                  _BrowseSection.plugin(library),
              ],
              labelOf: (candidate) => candidate.label(),
              selected: section,
              onSelect: onSelectSection,
            ),
          ),
        ),
        // Nothing to browse *and* something hidden. The shelves below are all
        // drawn from the listed music, so when every built-in one is empty the
        // reason may well be the group above — and a screen that goes quiet
        // without saying why reads as a screen with nothing on it.
        if (recent.isEmpty &&
            artists.isEmpty &&
            genres.isEmpty &&
            hiddenCount > 0)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.lg, gutter, 0),
            sliver: SliverToBoxAdapter(
              child: Text(
                'There is nothing to browse yet. $_hiddenNote '
                'Show one to bring its music back.',
                style: AppType.metadata.copyWith(
                  color: context.music.textSecondary,
                ),
              ),
            ),
          ),
        if (shows(_BrowseSection.recent) && recent.isNotEmpty) ...[
          _sectionGap,
          SliverPadding(
            padding: headerPadding,
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Recently added',
                count: recent.length,
                actionLabel: 'All albums',
                onAction: () => AppNavigator.openAlbums(context),
                expressive: false,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: MediaShelf(
              itemCount: recent.length,
              padding: EdgeInsets.symmetric(horizontal: gutter),
              itemBuilder: (context, index, width) {
                final album = recent[index];
                return AlbumTile(
                  album: album,
                  width: width,
                  onTap: () => AppNavigator.openAlbum(context, album),
                  like: AlbumLikeButton(album: album),
                );
              },
            ),
          ),
        ],
        if (shows(_BrowseSection.artists) && artists.isNotEmpty) ...[
          _sectionGap,
          SliverPadding(
            padding: headerPadding,
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Artists',
                count: artists.length,
                actionLabel: 'All artists',
                onAction: () => AppNavigator.openArtists(context),
                expressive: false,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: MediaShelf(
              itemCount: artists.length,
              padding: EdgeInsets.symmetric(horizontal: gutter),
              centeredLabels: true,
              itemBuilder: (context, index, width) => ArtistTile(
                artist: artists[index],
                width: width,
                onTap: () => AppNavigator.openArtist(context, artists[index]),
              ),
            ),
          ),
        ],
        if (shows(_BrowseSection.genres) && genres.isNotEmpty) ...[
          _sectionGap,
          SliverPadding(
            padding: headerPadding,
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Genres',
                count: genres.length,
                expressive: false,
              ),
            ),
          ),
          SliverPadding(
            padding: rowPadding,
            sliver: SliverList.builder(
              itemCount: genres.length,
              itemBuilder: (context, index) => _GenreRow(
                label: genres[index].label,
                count: genres[index].count,
              ),
            ),
          ),
        ],
        // One shelf per plugin that publishes a catalogue — a service's own
        // popular chart (or its natural order, when it has no chart), asked
        // for exactly as it is and never re-ranked by anything this app
        // computes. See [PluginCatalog.browse].
        for (final library in browsablePlugins)
          if (shows(_BrowseSection.plugin(library)) &&
              (pluginAlbums[library.id]?.isNotEmpty ?? false)) ...[
            _sectionGap,
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'New from ${library.name}',
                  count: pluginAlbums[library.id]!.length,
                  actionLabel: 'See all',
                  onAction: () =>
                      AppNavigator.openLibraryDetail(context, library),
                  expressive: false,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: MediaShelf(
                itemCount: pluginAlbums[library.id]!.length,
                padding: EdgeInsets.symmetric(horizontal: gutter),
                itemBuilder: (context, index, width) {
                  final album = pluginAlbums[library.id]![index];
                  return AlbumTile(
                    album: album,
                    width: width,
                    onTap: () => AppNavigator.openAlbum(context, album),
                    like: AlbumLikeButton(album: album),
                  );
                },
              ),
            ),
          ],
        SliverToBoxAdapter(
          child: SizedBox(height: listBottomPadding(context).bottom),
        ),
      ],
    );
  }

  /// The space between two sections. Space is the separator in this design —
  /// there is no rule and no card edge to do it instead.
  static const _sectionGap = SliverToBoxAdapter(
    child: SizedBox(height: AppSpace.xl),
  );
}

/// The one line Explore keeps of what used to be a whole section: how many
/// libraries this phone can reach, and the way to see the rest of them.
///
/// Fixed height regardless of whether there are two sources or twenty — see
/// [LibrariesScreen], which is where the list itself, the hide and show
/// actions and the reach sentence now live.
class _LibrariesSummaryRow extends StatelessWidget {
  const _LibrariesSummaryRow({required this.reachableCount});

  final int reachableCount;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final standing =
        '${pluralize(reachableCount, 'library', 'libraries')} connected';

    return Semantics(
      button: true,
      label: 'Libraries, $standing',
      onTap: () => AppNavigator.openLibraries(context),
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => AppNavigator.openLibraries(context),
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xs),
            child: Row(
              children: [
                Icon(Icons.hub_outlined, size: 20, color: music.textSecondary),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    'Libraries',
                    style: AppType.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Text(
                  standing,
                  style: AppType.metadata.copyWith(color: music.textSecondary),
                ),
                const SizedBox(width: AppSpace.xxs),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: music.textDisabled,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One genre, as a row.
///
/// Rows rather than a wrap of chips, and rows rather than tiles: a genre is a
/// way through to a run of songs, not an object with a cover, and giving it a
/// square would be inventing artwork the library does not have.
class _GenreRow extends StatelessWidget {
  const _GenreRow({required this.label, required this.count});

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      label: '$label, ${pluralize(count, 'song')}',
      onTap: () => AppNavigator.openGenre(context, label),
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => AppNavigator.openGenre(context, label),
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: AppType.body,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Text(
                  '$count',
                  style: AppType.monoSmall.copyWith(color: music.textSecondary),
                ),
                const SizedBox(width: AppSpace.xs),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: music.textDisabled,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The results, as one set with the source kept as a subheading.
///
/// Artists and albums are not grouped, and that is a statement about the
/// library rather than a shortcut: an artist's records can sit on two different
/// machines, and splitting "Kanye West" into two entries under two headings
/// would describe the storage instead of the music. Songs *are* grouped,
/// because a song is one file and it is somewhere.
class _Results extends StatelessWidget {
  const _Results({
    required this.results,
    required this.filter,
    required this.source,
    required this.mobile,
    required this.groups,
    required this.loadingMore,
    required this.hasMore,
    required this.onLoadMore,
  });

  final SearchResults results;
  final _Filter filter;

  /// Narrows the results down to one library. [_Source.all] leaves everything
  /// as it was, which is what makes not touching the chip row behave exactly
  /// as it always has.
  final _Source source;

  /// What [_Source.matches] resolves a track's library against.
  final MobileController mobile;

  final List<SourceGroup> groups;

  /// Whether a further page is on its way.
  final bool loadingMore;

  /// Whether any plugin has more of this answer to give.
  final bool hasMore;

  /// Asks for the next page. Cheap to call more than once — the catalogue
  /// ignores it while a page is already in flight.
  final VoidCallback onLoadMore;

  /// How close to the end is close enough to ask for more.
  ///
  /// Two screens rather than the last pixel, so the next page is usually
  /// already there by the time the reader arrives. A trigger at the very bottom
  /// is a trigger that always stops the scroll.
  static const _reachAhead = 1200.0;

  bool _shows(_Filter section) => filter == _Filter.all || filter == section;

  /// [groups], narrowed to [source]. Each group is already keyed by the same
  /// id [source] matches against, so narrowing is a lookup rather than a
  /// second pass over every track.
  List<SourceGroup> get _groups => source == _Source.all
      ? groups
      : [
          for (final group in groups)
            if (group.id == source.key) group,
        ];

  /// [results.videos], narrowed to [source] the same way the songs above are.
  List<Track> get _videos => source == _Source.all
      ? results.videos
      : results.videos.where((t) => source.matches(t, mobile)).toList();

  /// Albums and artists are not attributed to one library — see this file's
  /// class doc comment on why — so [source] narrows them by whether any of
  /// their own tracks match rather than by being assigned one themselves.
  List<Album> get _albums => source == _Source.all
      ? results.albums
      : results.albums
            .where((a) => a.tracks.any((t) => source.matches(t, mobile)))
            .toList();

  List<Artist> get _artists => source == _Source.all
      ? results.artists
      : results.artists
            .where((a) => a.tracks.any((t) => source.matches(t, mobile)))
            .toList();

  /// What to say when the kind filter, the source filter, or both together
  /// leave nothing to show — even though the search itself found something.
  String get _emptyFilterMessage {
    final kindNarrowed = filter != _Filter.all;
    final sourceNarrowed = source != _Source.all;
    if (kindNarrowed && sourceNarrowed) {
      return 'There are matches, but not from ${source.label} in this '
          'category. Try "All".';
    }
    if (sourceNarrowed) {
      return 'There are matches, but not from ${source.label}. Try "All".';
    }
    return 'There are matches, but not in this category. Try "All".';
  }

  @override
  Widget build(BuildContext context) {
    final groups = _groups;
    final albums = _albums;
    final artists = _artists;
    final videos = _videos;
    final showArtists = _shows(_Filter.artists) && artists.isNotEmpty;
    final showAlbums = _shows(_Filter.albums) && albums.isNotEmpty;
    final showTracks = _shows(_Filter.songs) && groups.isNotEmpty;
    // Their own filter now — see [_Filter.videos] for why that changed.
    final showVideos = _shows(_Filter.videos) && videos.isNotEmpty;

    if (!showArtists && !showAlbums && !showTracks && !showVideos) {
      return EmptyState(
        headline: 'NOT IN\nTHIS FILTER.',
        message: _emptyFilterMessage,
      );
    }

    final gutter = Layout.gutter(Layout.of(context));
    final headerPadding = EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs);
    final rowPadding = EdgeInsets.symmetric(horizontal: gutter - AppSpace.xs);

    return _WatchingScroll(
      // Reading the scroll rather than putting a sentinel at the bottom of the
      // list. A sentinel only fires once it has been *built*, which means it
      // has to be reached — and the point of asking early is that it should not
      // have to be.
      reachAhead: _reachAhead,
      onReachedEnd: onLoadMore,
      child: CustomScrollView(
        slivers: [
          if (showArtists) ...[
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'Artists',
                  count: artists.length,
                  expressive: false,
                ),
              ),
            ),
            SliverPadding(
              padding: rowPadding,
              sliver: SliverList.builder(
                itemCount: artists.length,
                itemBuilder: (context, index) {
                  final artist = artists[index];
                  return _ResultRow(
                    key: ValueKey('artist:${artist.key}'),
                    title: artist.name,
                    subtitle: pluralize(artist.tracks.length, 'song'),
                    artworkPath: artist.artworkPath,
                    shape: ArtworkShape.artist,
                    onTap: () => AppNavigator.openArtist(context, artist),
                  );
                },
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl)),
          ],
          if (showAlbums) ...[
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'Albums',
                  count: albums.length,
                  expressive: false,
                ),
              ),
            ),
            SliverPadding(
              padding: rowPadding,
              sliver: SliverList.builder(
                itemCount: albums.length,
                itemBuilder: (context, index) {
                  final album = albums[index];
                  return _ResultRow(
                    key: ValueKey('album:${album.key}'),
                    title: album.displayName,
                    subtitle: album.artist,
                    artworkPath: album.artworkPath,
                    shape: ArtworkShape.album,
                    onTap: () => AppNavigator.openAlbum(context, album),
                    like: AlbumLikeButton(album: album),
                  );
                },
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl)),
          ],
          if (showTracks)
            for (final group in groups) ...[
              SliverPadding(
                padding: headerPadding,
                // The source, in the quietest register the design has. It is a
                // note in the margin of the results, not a heading somebody
                // arrived at — which is the whole difference between one search
                // and one search per library.
                sliver: SliverToBoxAdapter(
                  child: UtilityLabel(
                    group.label,
                    trailing: '${group.tracks.length}',
                  ),
                ),
              ),
              SliverPadding(
                padding: rowPadding,
                sliver: TrackListSliver(
                  tracks: group.tracks,
                  queueTitle: 'Search results',
                  // The label above this run already names the library, and it
                  // names it once for the whole run rather than once per row.
                  // Repeating it under every song would make the grouping look
                  // like a coincidence. The state is not withheld with it: a
                  // result from a library that is asleep still says so.
                  showSource: false,
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: AppSpace.lg)),
            ],
          // Last, and headed rather than folded in among the releases.
          //
          // These are what the service's users uploaded rather than what its
          // catalogue licensed: the remix, the demo, the live take, the song that
          // was never released anywhere else. Worth having — often it is the only
          // copy in existence — and worth saying so about, because one popular
          // song can carry thirty covers of itself and mixing them into the run
          // above would bury the record under them.
          if (showVideos) ...[
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'Videos',
                  count: videos.length,
                  expressive: false,
                ),
              ),
            ),
            SliverPadding(
              padding: rowPadding,
              sliver: TrackListSliver(
                tracks: videos,
                queueTitle: 'Search results',
                // The heading above says where the whole run came from, once,
                // for the same reason the source labels do.
                showSource: false,
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: AppSpace.lg)),
          ],
          // The foot of the answer: a spinner while a page is on its way, and
          // a button when there is more to be had and nothing has asked for it.
          //
          // The button is not a fallback for a scroll that failed to fire — it
          // is the answer to the case the scroll cannot cover. A first page
          // that fits the screen produces no scroll at all, so nothing would
          // ever reach the end of it, and the reader would be looking at five
          // results with no way to learn there are forty more.
          //
          // Nothing is drawn once the answer is exhausted. The end of the list
          // is the end of the list, and a line saying so is a line under every
          // search somebody scrolls to the bottom of.
          if (hasMore || loadingMore)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(gutter, AppSpace.md, gutter, 0),
                child: Center(
                  child: loadingMore
                      ? const AdaptiveSpinner(size: 18)
                      : AppButton(
                          label: 'Load more',
                          variant: AppButtonVariant.secondary,
                          onPressed: onLoadMore,
                        ),
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: SizedBox(height: listBottomPadding(context).bottom),
          ),
        ],
      ),
    );
  }
}

/// Calls [onReachedEnd] whenever a scroll comes within [reachAhead] of the
/// bottom of its [child].
///
/// Its own widget rather than a `NotificationListener` written inline, because
/// the alternative — a sentinel sliver at the end of the list — has a flaw that
/// is easy to miss: a sentinel fires when it is *built*, so it has to be
/// scrolled to, and the whole point of asking early is that it should not have
/// to be.
class _WatchingScroll extends StatelessWidget {
  const _WatchingScroll({
    required this.reachAhead,
    required this.onReachedEnd,
    required this.child,
  });

  final double reachAhead;
  final VoidCallback onReachedEnd;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.vertical &&
            notification.metrics.extentAfter < reachAhead) {
          onReachedEnd();
        }
        // False: this is being watched, not consumed. Returning true would stop
        // the notification here and take the scrollbar and the overscroll glow
        // with it.
        return false;
      },
      child: child,
    );
  }
}

/// What the field offers once it has the caret and nothing has been typed.
class _RecentSearches extends StatelessWidget {
  const _RecentSearches({
    required this.recents,
    required this.onSelect,
    required this.onClear,
  });

  final List<String> recents;
  final ValueChanged<String> onSelect;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final gutter = Layout.gutter(Layout.of(context));

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs),
          sliver: SliverToBoxAdapter(
            child: SectionHeader(
              title: 'Recent searches',
              count: recents.length,
              actionLabel: 'Clear',
              onAction: onClear,
              expressive: false,
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            gutter,
            0,
            gutter,
            listBottomPadding(context).bottom,
          ),
          sliver: SliverList.builder(
            itemCount: recents.length,
            itemBuilder: (context, index) {
              final term = recents[index];
              return Semantics(
                button: true,
                label: 'Search for $term',
                excludeSemantics: true,
                child: GestureDetector(
                  onTap: () => onSelect(term),
                  behavior: HitTestBehavior.opaque,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minHeight: AppSizes.minTouchTarget,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.history_rounded,
                          size: 18,
                          color: context.music.textDisabled,
                        ),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(
                          child: Text(
                            term,
                            style: AppType.body,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Icon(
                          Icons.north_west_rounded,
                          size: 16,
                          color: context.music.textDisabled,
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// An album or an artist, in a run of results.
///
/// The shape of the image is what says which one it is, so there is no type
/// label on the row (§5).
class _ResultRow extends StatelessWidget {
  const _ResultRow({
    required this.title,
    required this.subtitle,
    required this.shape,
    required this.onTap,
    this.artworkPath,
    this.like,
    super.key,
  });

  final String title;
  final String subtitle;
  final ArtworkShape shape;
  final String? artworkPath;
  final VoidCallback onTap;

  /// The heart, for the rows that have something to like. Albums do; artists
  /// do not, because a like in this product is a fact about a recording and an
  /// artist is not one.
  final Widget? like;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    // The row is one node and the heart is a second: an excluded node swallows
    // its children's own labels and actions, and the heart on a search result
    // has no other route — there is no overflow menu on these rows and no
    // long-press behind them.
    final body = Semantics(
      button: true,
      label: '$title, $subtitle',
      onTap: onTap,
      excludeSemantics: true,
      child: Row(
        children: [
          MusicArtwork(
            size: AppSizes.rowArtwork,
            shape: shape,
            path: artworkPath,
            label: title,
          ),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: AppType.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  subtitle,
                  style: AppType.metadata.copyWith(color: music.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      // The row's semantics are [body]'s. Left in, this detector would add a
      // second tappable node with no label wrapped around the labelled one.
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.xs),
        child: Row(
          children: [
            Expanded(child: body),
            if (like != null) ...[const SizedBox(width: AppSpace.xxs), like!],
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: music.textDisabled,
            ),
          ],
        ),
      ),
    );
  }
}

/// Every song filed under one genre.
///
/// Explore's own sub-destination, and it lives beside Explore rather than in a
/// feature directory of its own because a genre is not a thing this product
/// stores. It is a word on some of the files, counted at the moment somebody
/// asks — there is no `Genre` model, no genre page to edit, and nothing else in
/// the app that navigates here.
///
/// Deliberately [AppPage] over [TrackListView], the same pair every other list
/// in the product is, so a song reached through a genre offers exactly the same
/// row, menu, sync marks and play behaviour as it does anywhere else.
class GenreScreen extends StatelessWidget {
  const GenreScreen({required this.genre, super.key});

  /// The genre as it is written on the files, in the case the tags use.
  final String genre;

  @override
  Widget build(BuildContext context) {
    final needle = genre.trim().toLowerCase();
    // The visible list rather than the whole library: this is a way of browsing
    // what can be listened to, and the phone's own rule about what it is
    // willing to list has already been applied to it.
    //
    // Selected as the list and filtered here rather than selected as the
    // filtered list. A `where().toList()` inside the selector builds a new list
    // every time the store notifies — which is once per song played — and a new
    // list never compares equal to the last one, so the page would rebuild
    // behind its own playback.
    final source = context.select<LibraryStore, List<Track>>((s) => s.tracks);
    final tracks =
        source
            .where((t) => (t.genre?.trim().toLowerCase() ?? '') == needle)
            .toList()
          ..sort(compareTracksByTitle);
    final gutter = Layout.gutter(Layout.of(context));

    return Scaffold(
      backgroundColor: context.music.canvas,
      body: AppPage(
        title: genre,
        subtitle: tracks.isEmpty ? null : pluralize(tracks.length, 'song'),
        leading: AppIconButton(
          icon: AppIcons.back,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: tracks.isEmpty
            ? const []
            : [
                TransportButton(
                  icon: Icons.shuffle_rounded,
                  semanticLabel: 'Shuffle $genre',
                  onPressed: () => playAndShow(
                    context,
                    tracks,
                    queueTitle: genre,
                    shuffle: true,
                  ),
                ),
                PlayButton(
                  isPlaying: false,
                  size: PlayButton.small,
                  onPressed: () =>
                      playAndShow(context, tracks, queueTitle: genre),
                ),
              ],
        // The list carries its own padding: rows have 8pt of their own inside
        // them, so a list padded to the gutter sets its titles 8pt in from
        // every other page's left margin.
        padBody: false,
        body: tracks.isEmpty
            ? EmptyState(
                headline: 'NOTHING\nHERE NOW.',
                message: 'No song you can reach is tagged $genre.',
              )
            : TrackListView(
                tracks: tracks,
                queueTitle: genre,
                padding: EdgeInsets.fromLTRB(
                  gutter - AppSpace.xs,
                  0,
                  gutter - AppSpace.xs,
                  listBottomPadding(context).bottom,
                ),
              ),
      ),
    );
  }
}
