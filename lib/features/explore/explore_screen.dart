import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/localization/title_display.dart';
import '../../core/models/collections.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/search/search_coordinator.dart';
import '../../core/search/search_model.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/utils/haptics.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../core/widgets/watching_scroll.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../import/import_music_screen.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../pairing/pair_and_sync.dart';
import '../player/play_actions.dart';
import '../settings/plugins_settings_screen.dart' show addPlugin;
import '../settings/title_display_controller.dart';
import 'active_filter_chips.dart';
import 'libraries_screen.dart';
import 'playlist_detail_screen.dart';
import 'search_filter_sheet.dart';
import 'unified_results_view.dart';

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
/// others are two of a plugin's own published feeds, its real new-releases
/// feed and its real popular/trending feed, fetched fresh through
/// [PluginCatalog.newReleaseTrackIds] and [PluginCatalog.trendingTrackIds] —
/// facts the *plugin* already publishes rather than anything this app
/// computes about a person, which is what keeps this screen free of the
/// algorithmic-recommendation kind of "discovery". Neither shelf is ever
/// built from a plugin's whole local library, which also holds whatever a
/// search on that plugin has turned up — that stays search's own, temporary
/// result, never promoted onto a shelf meant to be curated. A library is a
/// library whether it is a computer, a friend's shelf or a plugin's
/// catalogue, so every one of those shelves is generated from whichever
/// libraries happen to be installed — nothing here is written about a
/// particular plugin by name.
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
///
/// ## What changed when the search stopped going through the track table
///
/// This screen used to search by asking every plugin to write what it found
/// into the track table and then running the ordinary library search over the
/// result. That was a good trade while the only question was *what matches*: a
/// plugin's songs got ranked beside local ones by the same code, grouped by the
/// same method, and drawn in the same rows with the same hearts, and this file
/// never had to merge two result sets and rank the join.
///
/// It had one flaw, and the flaw is the whole of this change. By the time a
/// result existed it had already lost the thing that produced it — a plugin's
/// songs came back carrying an origin no registered device matched, which is
/// why the grouped view was headed `NOT CONNECTED / 7` over results from a
/// service that had answered perfectly. You cannot narrow a search to two
/// sources, or explain why a third returned nothing, when the answer arrives
/// already merged and anonymous. So the asking moved to [SearchCoordinator],
/// which keeps the provenance, and this screen renders what it is told: the
/// heading over a run of results is [SearchSource.name] and nothing else, and
/// no provider is named anywhere in this file.
///
/// What did *not* change is everything above the results — the settle, the
/// recents on focus, the browse view when nothing is typed, and the one line
/// summarising the libraries. Those are about the act of searching rather than
/// about who answers.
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
  albums('Albums'),
  artists('Artists'),

  /// Uploads, on their own, and last.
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
  ///
  /// It sat third for a while, between Songs and Albums, and has moved to the
  /// end. Declaration order is row order here, and the three kinds before it are
  /// the three every music library has; uploads are the kind only some sources
  /// can produce at all. A row that reads *All · Songs · Albums · Artists ·
  /// Videos* puts the ordinary questions under the thumb and the specialist one
  /// where a specialist will still find it, and it matches the order the results
  /// themselves are stacked in below.
  videos('Videos');

  const _Filter(this.label);
  final String label;

  /// What this pill means to the search itself.
  ///
  /// The pill row and [SearchFilters.contentTypes] are two renderings of one
  /// decision, so only one of them is stored — the filters — and this is the
  /// mapping between them. Keeping both would be keeping two copies of the same
  /// fact, and the chip row is derived from the filters, so the first time they
  /// disagreed somebody would see `Songs ×` under a lit `All` pill.
  ///
  /// Null for [all], which is the empty set on the way in: `contentTypes` is
  /// documented as "empty means every type", and a set naming all four would be
  /// a narrowing that narrows nothing while still reading as narrowed
  /// everywhere [SearchFilters.isNarrowed] is asked.
  SearchContentType? get contentType => switch (this) {
    _Filter.all => null,
    _Filter.songs => SearchContentType.songs,
    _Filter.videos => SearchContentType.videos,
    _Filter.albums => SearchContentType.albums,
    _Filter.artists => SearchContentType.artists,
  };

  /// Which pill a set of content types lights.
  ///
  /// Anything the row cannot express — two types at once, which nothing in this
  /// screen can currently produce but the filter model allows — falls back to
  /// [all] rather than lighting one of them. A pill row that lit "Songs" while
  /// albums were also being returned would be describing the wrong search.
  static _Filter of(Set<SearchContentType> types) {
    if (types.length != 1) return _Filter.all;
    return _Filter.values.firstWhere(
      (filter) => filter.contentType == types.single,
      orElse: () => _Filter.all,
    );
  }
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

  /// How close to the end of the results is close enough to ask a plugin for
  /// its next page.
  ///
  /// Two screens rather than the last pixel, so the next page is usually
  /// already there by the time the reader arrives. A trigger at the very bottom
  /// is a trigger that always stops the scroll.
  static const _reachAhead = 1200.0;

  final _controller = TextEditingController();
  final _focus = FocusNode();

  Timer? _pending;
  String _query = '';

  /// Everything narrowing the search right now — the pill row's content type,
  /// and every answer given on the filter sheet.
  ///
  /// One object rather than a field per question, and held here rather than in
  /// the sheet, for the same reason `_filter` was held here before it: there is
  /// no moment where resetting a narrowing would read as anything but losing
  /// somebody's place. A sheet that owned its own answers would forget them the
  /// instant it was dragged away, which is the one gesture that must not be
  /// destructive.
  ///
  /// It is the session and not the disk, deliberately. A filter is a fact about
  /// the search somebody is in the middle of; reopening the app a day later to
  /// a library that silently excludes three sources is the failure mode this
  /// whole feature exists to prevent.
  SearchFilters _filters = SearchFilters.none;

  /// Which pill is lit, read back out of [_filters] rather than stored beside
  /// it. See [_Filter.of].
  _Filter get _filter => _Filter.of(_filters.contentTypes);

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

  /// Playlist shelves this screen has already asked for.
  final Set<String> _playlistsLoaded = {};

  // The genre facets, held between builds because computing them is a pass over
  // every song, and this screen rebuilds whenever a computer wakes up or a
  // download lands.
  //
  // The results themselves are no longer memoised here, and the field they were
  // memoised into is gone with them. It existed because `LibraryStore.search`
  // walked every track, album and artist on every call and this screen calls
  // build on every keystroke — so the answer had to be cached against the query
  // and the list it was computed from. [SearchCoordinator] runs once per settled
  // query and publishes what it has, so build now reads a value rather than
  // computing one, and a cache in front of a field read is a cache that can go
  // stale for nothing.
  List<Track>? _genresFrom;
  List<({String label, int count})> _genres = const [];

  /// The last term handed to the coordinator, so a rebuild does not re-ask.
  ///
  /// The fields that used to sit beside this one — whether the plugins were
  /// still answering, what had failed, whether the answer was partial — are
  /// gone, and not because they stopped mattering. They are on
  /// [UnifiedSearchResults] now, alongside the results they describe, which is
  /// the only place they can be right: "still answering" held next to a result
  /// set it was not computed with is a spinner that outlives its own search.
  String? _asked;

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

  /// The one place the query moves, so every source is asked exactly once per
  /// settled search rather than once per rebuild.
  void _setQuery(String value) {
    setState(() => _query = value);
    _ask(value);
  }

  /// Sends the current query and the current narrowing to every source at once.
  ///
  /// This is the whole of what used to be `_askPlugins`, and the difference is
  /// where the answer lands. Plugins used to write their results into the track
  /// table and let the ordinary library search find them, which meant a plugin
  /// song arrived indistinguishable from a local one — good for ranking, fatal
  /// for saying where anything came from. [SearchCoordinator.run] keeps the
  /// answers apart and hands back one set with the provenance on it, so this
  /// screen no longer has to merge anything and can no longer mislabel it.
  ///
  /// Cheap to call for a query already in flight: the guard below is here so
  /// that a rebuild for an unrelated reason does not restart a round trip that
  /// two sources are halfway through.
  void _ask(String value) {
    final term = value.trim();
    final coordinator = context.read<SearchCoordinator>();

    if (term.isEmpty) {
      _asked = null;
      coordinator.clear();
      return;
    }
    if (_asked == term) return;

    _asked = term;
    unawaited(coordinator.run(term, _filters));
  }

  /// Applies a change made on the filter sheet or in the chip row.
  ///
  /// Re-runs immediately rather than waiting for the next keystroke, because a
  /// filter is a deliberate act on a query that is already on screen — the
  /// 160ms settle exists to skip the intermediate states of a typing burst, and
  /// there is no such thing as an intermediate state of a tap.
  ///
  /// The re-run goes around [_ask]'s guard on purpose: the term has not
  /// changed, and it is the narrowing that has.
  void _applyFilters(SearchFilters next) {
    setState(() => _filters = next);
    final term = _query.trim();
    if (term.isEmpty) return;
    _asked = term;
    unawaited(context.read<SearchCoordinator>().run(term, next));
  }

  /// Opens the sheet that holds everything the pill row does not.
  Future<void> _openFilters() async {
    Haptics.press();
    await showSearchFilterSheet(
      context,
      filters: _filters,
      // Whatever is installed and connected at the moment the sheet opens.
      // Read rather than watched: a sheet is a modal moment, and a source list
      // that reordered itself under somebody's thumb because a computer woke up
      // would move the row they were reaching for.
      sources: context.read<SearchCoordinator>().sources,
      onChanged: _applyFilters,
    );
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

  void _ensurePlaylistsLoaded(
    List<MusicLibrary> plugins,
    PluginCatalog catalog,
  ) {
    for (final library in plugins) {
      final pluginId = library.pluginId;
      if (pluginId == null || !_playlistsLoaded.add(pluginId)) continue;
      unawaited(catalog.loadPlaylists(pluginId));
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

    // Watched rather than selected, and it is the one notifier on this screen
    // that earns it. Everything else here notifies for a dozen reasons and is
    // read through a `select` that throws most of them away; the coordinator
    // notifies for exactly one — the answer moved — and every one of those is a
    // frame this screen has to draw. A selector in front of it would re-run on
    // each notification purely to conclude that yes, it should rebuild.
    final search = context.watch<SearchCoordinator>();
    final results = search.results;

    final hasQuery = _query.trim().isNotEmpty;
    final showRecents = !hasQuery && _focus.hasFocus && _recents.isNotEmpty;
    final gutter = Layout.gutter(Layout.of(context));

    // Composed once and then split, rather than asked for three times.
    // `MobileController.libraries` builds a fresh [MusicLibrary] per pairing on
    // every call, and for a library that has not yet said how big it is that
    // composition counts its songs out of the whole track table — so asking
    // `visibleLibraries`, then `hiddenLibraries`, then `libraries` again was
    // three walks of the same ground per build, on the one screen in the app
    // that rebuilds on every keystroke.
    //
    // It used to be four: the source grouping of the results was the fourth
    // caller. That one is gone entirely rather than optimised, because the
    // results now arrive grouped by the source that produced them — the tracks
    // never have to be sorted back into libraries by guessing at an origin id,
    // which is both cheaper and the fix for the mislabelling this rebuild is
    // named after.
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

    // The coordinator is told what exists rather than going and finding out,
    // and this is the line that keeps its own comment honest: composing a
    // library is the expensive operation in this corner of the app, and it has
    // already happened once, above, for this frame. A coordinator that read
    // `mobile.libraries` for itself would walk the track table again per source
    // per keystroke.
    //
    // Safe from inside build because [SearchCoordinator.updateSources] does not
    // notify — this widget is one of its listeners, and asking Provider to
    // rebuild something in the middle of its own build is the one thing that
    // would turn this into an error.
    //
    // Hidden libraries are handed over with the rest. A hidden library is a
    // source that is switched off, not a source that does not exist, and the
    // filter sheet has to be able to say so — leaving it out would produce the
    // silent exclusion this whole feature is meant to make visible.
    search.updateSources(libraries);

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
    final playlistPlugins = [
      for (final library in visible)
        if (library.isPluginLibrary &&
            catalog.playlistPluginIds.contains(library.pluginId))
          library,
    ];
    final pluginSources = <MusicLibrary>[
      ...browsablePlugins,
      for (final library in playlistPlugins)
        if (!browsablePlugins.any((item) => item.id == library.id)) library,
    ];
    // Deferred to the end of the frame rather than called straight from
    // build: `PluginCatalog.browse` notifies synchronously the moment it is
    // called (async functions run to their first `await` immediately), and
    // this widget is one of that notifier's own listeners — calling it mid
    // build would be asking Provider to rebuild something that is still in
    // the middle of building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ensurePluginsBrowsed(browsablePlugins, catalog);
      _ensurePlaylistsLoaded(playlistPlugins, catalog);
    });

    // Assembled here rather than in the empty state, which would otherwise be
    // four nested conditionals deep in a widget tree.
    final noMatches =
        'Nothing you can reach right now matches '
        '"${_query.trim()}".';
    final noMatchesMessage = hidden.isEmpty
        ? noMatches
        : '$noMatches ${_hiddenSentence(hidden.length, what: 'searched')}';

    // Selected rather than watched: the catalogue notifies for a dozen reasons
    // and only these two are drawn.
    final loadingMore = context.select<PluginCatalog, bool>(
      (catalog) => catalog.isSearchingMore,
    );
    final hasMore = context.select<PluginCatalog, bool>(
      (catalog) => catalog.hasMoreResults,
    );

    return WatchingScroll(
      reachAhead: _reachAhead,
      // Outside the page rather than around the results, and both halves of
      // that are forced.
      //
      // Outside, because the scrollable is now [AppPage]'s own
      // `CustomScrollView` — the results are slivers inside it. A listener
      // spliced in among those slivers would sit *below* the `Scrollable` that
      // emits the notifications, and they travel upwards, so it would never
      // hear one.
      //
      // Unconditional, with the query checked in the callback instead. This
      // used to wrap only the results, which meant the first keystroke swapped
      // the widget at that position — harmless while the header above it was
      // fixed, and not harmless now that the same subtree carries the search
      // field: a different widget type at the root of the page rebuilds the
      // field from scratch at the exact moment somebody is typing into it.
      onReachedEnd: () {
        if (!hasQuery) return;
        unawaited(context.read<PluginCatalog>().searchMore());
      },
      child: AppPage(
        title: 'Explore',
        // In the navigation bar's own bottom slot rather than in a block
        // pinned above the results, which is the whole of this screen's
        // rewrite. The field collapses as the answers are read and comes back
        // on the way up; before, a small phone with the keyboard open spent a
        // third of its viewport on chrome before the first result.
        searchField: AppSearchField(
          controller: _controller,
          focusNode: _focus,
          // Every library at once, which is what the field does — so the
          // placeholder says "your music" rather than naming a machine.
          hint: 'Search your music',
          onChanged: _onChanged,
          onSubmitted: _submit,
        ),
        // One control, beside the field, for every question the pill row does
        // not ask. It carries no count and no dot: the chips below already say
        // what is narrowing and are one tap from undoing it, and a badge here
        // would be the same fact stated a second time in a place it cannot be
        // acted on.
        actions: [
          _FilterButton(narrowed: _filters.isNarrowed, onTap: _openFilters),
        ],
        // Every sliver below already carries the gutter in its own padding —
        // the three bodies because their rows sit 8pt in from it, the three
        // boxes above them because they line up with those rows. A page-wide
        // inset on top of that would indent the whole screen twice.
        padBody: false,
        slivers: [
          // Drawn only over a search. The narrowing persists while somebody
          // browses — losing it between two searches would be the worse bug —
          // but the browse view below is not filtered by it, and a row of chips
          // over shelves they do not describe would be a caption on the wrong
          // photograph.
          if (hasQuery)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs),
                child: ActiveFilterChips(
                  filters: _filters,
                  sources: search.sources,
                  onChanged: _applyFilters,
                ),
              ),
            ),
          if (hasQuery && results.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
                child: _ScopeBar(
                  selected: _filter,
                  onSelect: (next) => _applyFilters(
                    _filters.copyWith(
                      contentTypes: next.contentType == null
                          ? const {}
                          : {next.contentType!},
                    ),
                  ),
                ),
              ),
            ),
          if (hasQuery && (!results.isSettled || results.failures.isNotEmpty))
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
                child: _SourceSearchNote(
                  stillAnswering: results.stillAnswering,
                  failures: results.failures,
                  sources: search.sources,
                ),
              ),
            ),
          if (hasQuery)
            UnifiedResultsView.sliver(
              results: results,
              contentType: _filter.contentType,
              // Selected on the value rather than watched: the preference
              // changes about once in the life of an install, and a `watch`
              // here would put a second subscription on this screen for a
              // value that never moves.
              titleDisplay: context
                  .select<TitleDisplayController, TitleDisplay>(
                    (titles) => titles.mode,
                  ),
              onSeeAll: (type) =>
                  _applyFilters(_filters.copyWith(contentTypes: {type})),
              // The empty set, and only the empty set. Null is every source
              // and never reaches this.
              noSourcesSelected: _filters.sourceIds?.isEmpty ?? false,
              onSelectAllSources: () =>
                  _applyFilters(_filters.copyWith(clearSourceIds: true)),
              // A search that came up empty while a library is hidden has two
              // possible explanations and the screen knows which ones apply,
              // so it says the second one out loud. Offered only here and not
              // under every search: a result set with matches in it is not
              // being explained by anything.
              noMatchesMessage: noMatchesMessage,
              noMatchesActionLabel: hidden.isEmpty
                  ? null
                  : hidden.length == 1
                  ? 'Show ${hidden.single.name}'
                  : 'Show hidden libraries',
              onNoMatchesAction: hidden.isEmpty
                  ? null
                  : () => _showAll(hidden, mobile),
              footerSlivers: [
                // The foot of the answer, and the one part of paging that did
                // not move to the coordinator: a plugin's own answer arrives a
                // page at a time and the catalogue is still what holds the
                // cursor into it. See [LoadMoreFooter] for why the results
                // page offers this as well as watching the scroll, and why
                // nothing at all is drawn once the answer is exhausted.
                if (loadingMore || hasMore)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        gutter,
                        AppSpace.md,
                        gutter,
                        0,
                      ),
                      child: LoadMoreFooter(
                        busy: loadingMore,
                        onPressed: () => unawaited(
                          context.read<PluginCatalog>().searchMore(),
                        ),
                      ),
                    ),
                  ),
              ],
            )
          else if (showRecents)
            _RecentSearches(
              recents: _recents,
              onSelect: _runSearch,
              onClear: _clearRecents,
            )
          else
            _Browse(
              // Passed rather than read again inside, so that the one frame
              // this screen builds describes one consistent moment.
              reachableLibraryCount: mobile.reachableLibraryCount,
              hiddenCount: hidden.length,
              genres: _genresOf(source),
              browsablePlugins: browsablePlugins,
              playlistPlugins: playlistPlugins,
              pluginSources: pluginSources,
              section: _browseSection,
              onSelectSection: (next) => setState(() => _browseSection = next),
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

/// What the other sources are doing, while and after they are asked.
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
///
/// ## What widened, and why the line is better for it
///
/// This was `_PluginSearchNote`, and it said "Searching your other libraries…"
/// because plugins were the only thing it could be waiting on and it had no way
/// to know which of them. Both halves are now answerable:
/// [UnifiedSearchResults.stillAnswering] names who is out, so the line names
/// them, and [UnifiedSearchResults.failures] is keyed by source id, so a
/// failure is attributed to a source by its own name instead of to "a plugin".
/// The behaviour is unchanged — a spinner and one caption, never a second
/// spinner and never a headline — because that part was already right.
///
/// The one thing that was dropped is the partial flag. It was a plugin-SDK fact
/// ("this service answered from two of its three indexes") that the federated
/// result set does not carry, and inventing a summary for it out of the fields
/// that *are* carried would have been this screen guessing at completeness.
class _SourceSearchNote extends StatelessWidget {
  const _SourceSearchNote({
    required this.stillAnswering,
    required this.failures,
    required this.sources,
  });

  /// Who has not answered yet, by name.
  final List<SearchSource> stillAnswering;

  /// What went wrong, keyed by source id.
  final Map<String, String> failures;

  /// Every source, only so that a failure's id can be turned back into a name.
  final List<SearchSource> sources;

  /// The name to put on [id], or null when there is none to be had.
  ///
  /// A source that failed and has since disappeared from the list is skipped
  /// rather than reported under its id. An id is not something anybody can act
  /// on, and a line reading `dev-4f21: timed out` is noise wearing the costume
  /// of a diagnostic.
  String? _nameOf(String id) {
    for (final source in sources) {
      if (source.id == id) return source.name;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    if (stillAnswering.isNotEmpty) {
      final names = stillAnswering.map((source) => source.name).join(', ');
      return Row(
        children: [
          const AdaptiveSpinner(size: 12),
          const SizedBox(width: AppSpace.xs),
          Expanded(
            child: Text(
              'Searching $names…',
              style: AppType.caption.copyWith(color: music.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );
    }

    final reported = [
      for (final entry in failures.entries)
        if (_nameOf(entry.key) case final name?) '$name: ${entry.value}',
    ];
    if (reported.isEmpty) return const SizedBox.shrink();

    return Semantics(
      liveRegion: true,
      child: Text(
        reported.join(' '),
        style: AppType.caption.copyWith(color: music.textDisabled),
      ),
    );
  }
}

/// The way into everything the pill row does not ask.
///
/// A glyph rather than a labelled button, and it sits in the field's own row
/// rather than under it, because it is a property of the search box and not a
/// fifth thing to consider before typing. The only state it carries is whether
/// anything is currently narrowing — drawn as the ordinary step up in ink
/// contrast this design uses for "selected", never as a dot, a count or a
/// coloured mark. The chips underneath say *what* is narrowing and undo it in
/// one tap; a badge here would restate that in the one place it cannot be
/// acted on.
class _FilterButton extends StatelessWidget {
  const _FilterButton({required this.narrowed, required this.onTap});

  final bool narrowed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      label: narrowed ? 'Filters, some applied' : 'Filters',
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        // Round, because the wash is drawn over a square target holding one
        // 20pt glyph and a six-point rectangle round a glyph reads as a bug.
        borderRadius: AppRadii.allPill,
        child: SizedBox(
          width: AppSizes.minTouchTarget,
          height: AppSizes.minTouchTarget,
          child: Icon(
            Icons.tune_rounded,
            size: 20,
            color: narrowed ? music.textPrimary : music.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Narrows the results to one kind, directly under the field that produced
/// them.
///
/// This is the scope bar, and it is now the platform's own control rather than
/// a row of the product's pills. Every phone OS has one answer to "narrow what
/// this search just returned" and it is a segmented control fixed under the
/// search field — iOS has drawn one there since the search bar had scope
/// buttons at all, and it is the shape a thumb has been trained on by every
/// system app that searches anything. A scrolling row of five outlined pills is
/// the shape a website has; it also let two of the five sit off the right edge
/// on a small phone, which is a filter you have to discover by dragging.
///
/// Five segments, which is one past what [AdaptiveSegmentedControl]'s own
/// argument is comfortable with, and the labels are what make it fit: the
/// longest here is seven characters where the case that argument is written
/// against — a five-way sort — has to fit "Relevance". See that widget's doc.
///
/// The browse view's own chip row is *not* this control and deliberately stays
/// a scrolling row: it has one chip per installed plugin, so its length is not
/// a design decision at all, and a segmented control cannot hold a set whose
/// size the product does not choose. See [_ChipBar].
class _ScopeBar extends StatelessWidget {
  const _ScopeBar({required this.selected, required this.onSelect});

  final _Filter selected;
  final ValueChanged<_Filter> onSelect;

  @override
  Widget build(BuildContext context) {
    return AdaptiveSegmentedControl(
      labels: [for (final filter in _Filter.values) filter.label],
      index: _Filter.values.indexOf(selected),
      onChanged: (index) => onSelect(_Filter.values[index]),
    );
  }
}

/// A horizontal row of pills, exactly one of which is selected.
///
/// Generic over what the pills are a row *of*, which today is one caller:
/// [_Browse]'s selector over the shelves and the installed plugins. It stayed
/// generic when the search's own scope row became [_ScopeBar] because what
/// makes this the right control is a property of the *set* rather than of the
/// browse view — a row whose length is decided by what somebody has installed
/// cannot be a segmented control, and the next such set should reach for this
/// rather than write a third one.
///
/// A raised surface and a step up in type contrast for the selected pill, never
/// the accent, which this design reserves for "this is the live thing" rather
/// than for a filter (§8).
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
            // A chip's own fill is opaque once it is selected, so it takes the
            // compression rather than the wash, and the selection click rather
            // than the navigation tap — see [Pressable].
            child: Pressable(
              onTap: () => onSelect(item),
              overlay: false,
              pressedScale: Pressable.cardScale,
              haptic: PressHaptic.toggle,
              child: AnimatedContainer(
                duration: AppMotion.of(context, AppMotion.fast),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
                decoration: BoxDecoration(
                  color: active ? music.surfaceRaised : Colors.transparent,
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
/// Deliberately one continuous run rather than a screen of panels, the same as
/// it always was — slivers now, in the page's own scroll rather than in a
/// scroll view of this widget's — but the panel this used to spend most of its
/// height on, the list of every library, is now the one-line
/// [_LibrariesSummaryRow] below. What replaced that height is music: this phone's own shelves plus
/// one shelf per plugin that publishes a catalogue, entirely data-driven —
/// nothing here is written about a particular plugin by name, so the shape of
/// this screen does not change whether none are installed or several are.
class _Browse extends StatelessWidget {
  const _Browse({
    required this.reachableLibraryCount,
    required this.hiddenCount,
    required this.genres,
    required this.browsablePlugins,
    required this.playlistPlugins,
    required this.pluginSources,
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

  /// Every visible plugin that registered read-only playlist browsing.
  final List<MusicLibrary> playlistPlugins;

  /// The union used for capability chips, including playlist-only plugins.
  final List<MusicLibrary> pluginSources;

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

    // Watched rather than selected: this is the one place the two plugin
    // shelves below actually change, and [PluginCatalog] notifies every time
    // a browse finishes on any plugin, not only this widget's own.
    final catalog = context.watch<PluginCatalog>();
    final store = context.read<LibraryStore>();

    // Turns a plugin's own ranked track ids into the albums they belong to,
    // in that same order, each album kept only at its first appearance. Never
    // `store.albums` filtered by origin — that list is every track a plugin
    // has ever surfaced, search included, and these two shelves are meant to
    // show only what the plugin itself just published as new or trending.
    List<Album> albumsFor(List<String> trackIds) {
      final albums = <Album>[];
      final seen = <String>{};
      for (final id in trackIds) {
        final track = store.trackById(id);
        if (track == null) continue;
        final album = store.albumByKey(track.albumKey);
        if (album == null || !seen.add(album.key)) continue;
        albums.add(album);
      }
      return albums;
    }

    // Composed once and then indexed by id, rather than filtered afresh for
    // the count, the shelf and the "is there anything here" check each shelf
    // below makes.
    final pluginNewAlbums = {
      for (final library in browsablePlugins)
        library.id: albumsFor(catalog.newReleaseTrackIds(library.pluginId!)),
    };
    final pluginTrendingAlbums = {
      for (final library in browsablePlugins)
        library.id: albumsFor(catalog.trendingTrackIds(library.pluginId!)),
    };
    final pluginPlaylists = {
      for (final library in playlistPlugins)
        library.id: catalog.playlistsFor(library.pluginId!),
    };

    // Only the chips that have something behind them.
    //
    // Every shelf below draws itself `if (…isNotEmpty)`, so a chip offered for
    // an empty one is a filter whose only possible result is a blank page —
    // which is what "Genres" was on a library of files nobody tagged, and what
    // "Artists" and "Recently added" are on a phone that has only just paired.
    // The plugin chips have always been conditional, for exactly this reason;
    // the built-in three were not, and being built in is not a reason to be
    // offered when there is nothing to show.
    final sections = [
      _BrowseSection.all,
      if (recent.isNotEmpty) _BrowseSection.recent,
      if (artists.isNotEmpty) _BrowseSection.artists,
      if (genres.isNotEmpty) _BrowseSection.genres,
      for (final library in pluginSources) _BrowseSection.plugin(library),
    ];

    // A chip can vanish under a selection — the last tagged song leaves the
    // library, a plugin is removed — and a selection pointing at a chip that is
    // no longer there would leave the page blank with nothing lit to explain
    // it. Falling back to "All" shows the music that is still here.
    final selected = sections.contains(section) ? section : _BrowseSection.all;

    final showsAll = selected == _BrowseSection.all;
    bool shows(_BrowseSection candidate) => showsAll || selected == candidate;

    // A group rather than a scroll view of its own: the page above holds the
    // scroll now, and these shelves are a run inside it. Staying a widget —
    // rather than a `List<Widget>` the screen splices in — is what keeps the
    // `watch` above scoped to this element. Spread into [ExploreScreen]'s own
    // build, every browse finishing on any plugin would rebuild the whole
    // screen, search field included.
    return SliverMainAxisGroup(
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
                // First of the three, and deliberately so. The other two ask
                // for something the person may not have — a computer running
                // Swayve on this Wi-Fi, an account with a service a plugin
                // covers — and this one asks only for music they are already
                // carrying. It is also the only row here that cannot fail: no
                // pairing to complete, no network, no permission to refuse.
                //
                // It appears in the introduction as well, and the two are the
                // same flow. Somebody who skipped the introduction, or who
                // chose "I'll do this later" and came back a week on, has to
                // find it, and Explore is where the app already says the
                // sentence "find more music" out loud.
                SourceActionRow(
                  icon: Icons.smartphone_rounded,
                  label: 'Music on this phone',
                  onTap: () => openImportMusic(context),
                ),
                SourceActionRow(
                  icon: Icons.add_rounded,
                  label: LibraryWords.connect,
                  onTap: () => pairAndSync(context),
                ),
                SourceActionRow(
                  icon: Icons.extension_rounded,
                  label: 'Add a plugin…',
                  onTap: () => addPlugin(context),
                ),
              ],
            ),
          ),
        ),
        // "All" on its own narrows nothing. A bar of one chip is a control that
        // cannot be operated, and it sits where the music should be.
        if (sections.length > 1)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.md, gutter, 0),
            sliver: SliverToBoxAdapter(
              child: _ChipBar<_BrowseSection>(
                items: sections,
                labelOf: (candidate) => candidate.label(),
                selected: selected,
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
        // Two shelves per plugin that publishes a catalogue — the service's
        // own real new-releases feed and its own real popular/trending feed
        // (or its natural order, when it has no chart), each asked for
        // exactly as it is and never re-ranked or merged with anything this
        // app computes, including anything a search on that plugin ever
        // turned up. See [PluginCatalog.newReleaseTrackIds] and
        // [PluginCatalog.trendingTrackIds].
        for (final library in pluginSources) ...[
          if (shows(_BrowseSection.plugin(library)) &&
              (pluginNewAlbums[library.id]?.isNotEmpty ?? false)) ...[
            _sectionGap,
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'New from ${library.name}',
                  count: pluginNewAlbums[library.id]!.length,
                  actionLabel: 'See all',
                  onAction: () =>
                      AppNavigator.openLibraryDetail(context, library),
                  expressive: false,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: MediaShelf(
                itemCount: pluginNewAlbums[library.id]!.length,
                padding: EdgeInsets.symmetric(horizontal: gutter),
                itemBuilder: (context, index, width) {
                  final album = pluginNewAlbums[library.id]![index];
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
          if (shows(_BrowseSection.plugin(library)) &&
              (pluginTrendingAlbums[library.id]?.isNotEmpty ?? false)) ...[
            _sectionGap,
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'Trending on ${library.name}',
                  count: pluginTrendingAlbums[library.id]!.length,
                  actionLabel: 'See all',
                  onAction: () =>
                      AppNavigator.openLibraryDetail(context, library),
                  expressive: false,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: MediaShelf(
                itemCount: pluginTrendingAlbums[library.id]!.length,
                padding: EdgeInsets.symmetric(horizontal: gutter),
                itemBuilder: (context, index, width) {
                  final album = pluginTrendingAlbums[library.id]![index];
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
          if (shows(_BrowseSection.plugin(library)) &&
              (pluginPlaylists[library.id]?.isNotEmpty ?? false)) ...[
            _sectionGap,
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'Playlists on ${library.name}',
                  count: pluginPlaylists[library.id]!.length,
                  actionLabel: 'See all',
                  onAction: () =>
                      AppNavigator.openPluginPlaylists(context, library),
                  expressive: false,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: MediaShelf(
                itemCount: pluginPlaylists[library.id]!.length,
                padding: EdgeInsets.symmetric(horizontal: gutter),
                itemBuilder: (context, index, width) {
                  final playlist = pluginPlaylists[library.id]![index];
                  return PlaylistTile(
                    playlist: playlist,
                    width: width,
                    onTap: () => AppNavigator.openPlaylist(context, playlist),
                  );
                },
              ),
            ),
          ],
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
        '${pluralize(reachableCount, LibraryWords.noun, LibraryWords.nounPlural)}'
        ' connected';

    return Semantics(
      button: true,
      label: '${LibraryWords.libraries}, $standing',
      onTap: () => AppNavigator.openLibraries(context),
      excludeSemantics: true,
      child: Pressable(
        onTap: () => AppNavigator.openLibraries(context),
        padding: const EdgeInsets.all(AppSpace.xs),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
          child: Row(
            children: [
              Icon(Icons.hub_outlined, size: 20, color: music.textSecondary),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text(
                  LibraryWords.libraries,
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
      child: Pressable(
        onTap: () => AppNavigator.openGenre(context, label),
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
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
    );
  }
}

/// What the field offers once it has the caret and nothing has been typed.
///
/// A sliver, like the two bodies it alternates with — the scroll belongs to the
/// page above, not to whichever of the three is currently drawn in it.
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

    return SliverMainAxisGroup(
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
                child: Pressable(
                  onTap: () => onSelect(term),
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
        slivers: [
          if (tracks.isEmpty)
            // `hasScrollBody: false` rather than an [AppPage.fill] beside a
            // second [AppPage]: [EmptyState] is a `Center` inside a
            // `SingleChildScrollView`, so an unbounded sliver would let it
            // collapse to its intrinsic height and stop centring. One page
            // either way keeps the title, the bar and the back chevron from
            // being built twice out of two different constructors.
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                headline: 'NOTHING\nHERE NOW.',
                message: 'No song you can reach is tagged $genre.',
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                gutter - AppSpace.xs,
                0,
                gutter - AppSpace.xs,
                listBottomPadding(context).bottom,
              ),
              sliver: TrackListSliver(tracks: tracks, queueTitle: genre),
            ),
        ],
      ),
    );
  }
}
