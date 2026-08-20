import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/localization/title_display.dart';
import '../../core/models/collections.dart';
import '../../core/models/music_library.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/search/search_coordinator.dart';
import '../../core/search/search_model.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/touch.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/watching_scroll.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../explore/unified_results_view.dart';
import '../library/like_actions.dart';
import '../settings/title_display_controller.dart';

/// Which kind of result the user wants to see.
enum _Filter {
  all('All'),
  songs('Songs'),
  albums('Albums'),
  artists('Artists');

  const _Filter(this.label);
  final String label;

  /// What this pill means to the search itself. Null for [all] — see
  /// `ExploreScreen`'s copy of the same mapping, which this mirrors. No
  /// [SearchContentType.videos] entry: nothing on this computer's own disk or
  /// behind a plugin search here has ever claimed to be an upload rather than
  /// a song, and a pill for a kind that can never populate would be an
  /// interface lying about what it can do.
  SearchContentType? get contentType => switch (this) {
    _Filter.all => null,
    _Filter.songs => SearchContentType.songs,
    _Filter.albums => SearchContentType.albums,
    _Filter.artists => SearchContentType.artists,
  };

  static _Filter of(SearchContentType? type) => switch (type) {
    null => _Filter.all,
    SearchContentType.songs => _Filter.songs,
    SearchContentType.albums => _Filter.albums,
    SearchContentType.artists => _Filter.artists,
    SearchContentType.videos => _Filter.all,
  };
}

/// Search across this computer's own library and every enabled plugin.
///
/// It used to search only what was already on disk — a computer has no
/// paired library to merge the way a phone does, so there was only ever one
/// source to ask, and asking it needed no round trip. A plugin is a second
/// source, and once there can be more than one, this goes through
/// [SearchCoordinator] exactly as `ExploreScreen` does: one query, sent to
/// every source that can answer, the results kept apart by who produced them
/// rather than merged into an anonymous list. What does not follow is
/// anything about *other* machines — this screen has no source picker, no
/// availability filter and no sort order, because there is no second
/// computer here to choose between and nothing in [SearchFilters] beyond
/// content type answers a question this window can actually ask.
///
/// Nothing is typed yet and something can still be shown: every plugin that
/// publishes a catalogue gets a shelf of its own real new-releases and
/// trending feeds, the same facts `ExploreScreen`'s browse view draws from
/// [PluginCatalog.newReleaseTrackIds] and [PluginCatalog.trendingTrackIds] —
/// never anything this app computes about a person.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => SearchScreenState();
}

/// Public so the desktop shell can reach [SearchScreenState.focusField]
/// through a `GlobalKey`. The shell's top bar is a way into this screen's
/// field, not a second field of its own — two search boxes on one window,
/// each with its own idea of the current query, is the thing this avoids.
class SearchScreenState extends State<SearchScreen> {
  static const _maxRecents = 8;

  /// Long enough to skip the intermediate queries of an ordinary typing burst,
  /// short enough that the results still feel like they are keeping up.
  static const _settle = Duration(milliseconds: 160);

  /// How close to the end of the results is close enough to ask a plugin for
  /// its next page. See `ExploreScreen`'s copy of the same constant.
  static const _reachAhead = 1200.0;

  final _controller = TextEditingController();
  final _focus = FocusNode();

  Timer? _pending;
  String _query = '';
  _Filter _filter = _Filter.all;
  List<String> _recents = const [];

  /// Plugins this screen has already asked to publish their catalogue, so a
  /// rebuild triggered by an unrelated notification does not ask again. See
  /// `ExploreScreen._pluginsBrowsed`, which this is a copy of.
  final Set<String> _pluginsBrowsed = {};

  /// The last term handed to the coordinator, so a rebuild does not re-ask.
  String? _asked;

  @override
  void initState() {
    super.initState();
    _recents = _loadRecents();
  }

  @override
  void dispose() {
    _pending?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Puts the caret in the search field.
  ///
  /// Called by the desktop shell after it has switched to this destination, so
  /// clicking the search bar at the top of the window — or pressing Ctrl+K —
  /// lands somebody able to type rather than looking at an empty box.
  void focusField() => _focus.requestFocus();

  AppDatabase get _db => context.read<AppDatabase>();

  List<String> _loadRecents() {
    final raw = _db.getSetting(SettingKeys.recentSearches) ?? '';
    return raw.split('\n').where((line) => line.trim().isNotEmpty).toList();
  }

  /// Remembers a search once it has actually been used, so the list is of
  /// things the user looked for — not of every prefix they typed on the way.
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
    _ask(value, _filter);
  }

  /// Sends the current query and the current filter to every source at once.
  ///
  /// Cheap to call for a query already in flight: the guard below is here so
  /// that a rebuild for an unrelated reason does not restart a round trip a
  /// plugin is halfway through.
  void _ask(String value, _Filter filter) {
    final term = value.trim();
    final coordinator = context.read<SearchCoordinator>();

    if (term.isEmpty) {
      _asked = null;
      coordinator.clear();
      return;
    }
    if (_asked == term) return;

    _asked = term;
    unawaited(coordinator.run(term, _filtersFor(filter)));
  }

  /// Picking a filter pill re-runs immediately rather than waiting for the
  /// next keystroke, because choosing a pill is a deliberate act on a query
  /// that is already on screen and there is no such thing as an intermediate
  /// state of a tap. Goes around [_ask]'s guard on purpose: the term has not
  /// changed, and it is the narrowing that has.
  void _selectFilter(_Filter next) {
    setState(() => _filter = next);
    final term = _query.trim();
    if (term.isEmpty) return;
    _asked = term;
    unawaited(context.read<SearchCoordinator>().run(term, _filtersFor(next)));
  }

  SearchFilters _filtersFor(_Filter filter) => SearchFilters(
    contentTypes: filter.contentType == null ? const {} : {filter.contentType!},
  );

  /// Asks every plugin in [plugins] to publish its catalogue, once each. See
  /// `ExploreScreen._ensurePluginsBrowsed`, which this is a copy of.
  void _ensurePluginsBrowsed(
    List<MusicLibrary> plugins,
    PluginCatalog catalog,
  ) {
    for (final library in plugins) {
      final pluginId = library.pluginId;
      if (pluginId == null || !_pluginsBrowsed.add(pluginId)) continue;
      unawaited(catalog.browse(pluginId));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Watched rather than selected: every plugin library and every shelf
    // below is derived from this, and it is the one notifier on this screen
    // that earns a plain watch — see `ExploreScreen`'s identical reasoning on
    // its own `PluginCatalog` subscription.
    final catalog = context.watch<PluginCatalog>();
    final pluginLibraries = catalog.libraries;

    // This computer's own library, described the same way `MobileController`
    // describes a phone's — see [MusicLibrary.onThisDevice]. There is no
    // paired library to merge on a computer, so this and the plugins above
    // are the whole of what [SearchCoordinator] is told about.
    final downloaded = context.select<LibraryStore, int>(
      (store) => store.downloadedCount,
    );
    final deviceName = context.read<DesktopController>().identity.name;

    final coordinator = context.read<SearchCoordinator>();
    // Safe from inside build for the reason `ExploreScreen.build` gives for
    // its own identical call: `SearchCoordinator.updateSources` does not
    // notify, so this cannot turn into asking Provider to rebuild something
    // still in the middle of building.
    coordinator.updateSources([
      MusicLibrary.onThisDevice(name: deviceName, trackCount: downloaded),
      ...pluginLibraries,
    ]);

    final browsablePlugins = [
      for (final library in pluginLibraries)
        if (catalog.canBrowse(library.pluginId!)) library,
    ];
    // Deferred to the end of the frame rather than called straight from
    // build — see `ExploreScreen`'s identical comment on its own call.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _ensurePluginsBrowsed(browsablePlugins, catalog),
    );

    final search = context.watch<SearchCoordinator>();
    final results = search.results;

    final hasQuery = _query.trim().isNotEmpty;
    final gutter = Layout.gutter(Layout.of(context));

    final loadingMore = context.select<PluginCatalog, bool>(
      (c) => c.isSearchingMore,
    );
    final hasMore = context.select<PluginCatalog, bool>(
      (c) => c.hasMoreResults,
    );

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
                Text('Search', style: AppType.heading),
                const SizedBox(height: AppSpace.md),
                AppSearchField(
                  controller: _controller,
                  focusNode: _focus,
                  onChanged: _onChanged,
                  onSubmitted: _submit,
                ),
              ],
            ),
          ),
          if (hasQuery && results.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
              child: _FilterBar(selected: _filter, onSelect: _selectFilter),
            ),
          Expanded(
            child: !hasQuery
                ? _Idle(
                    recents: _recents,
                    onSelectRecent: _runSearch,
                    onClearRecents: _clearRecents,
                    browsablePlugins: browsablePlugins,
                  )
                : WatchingScroll(
                    reachAhead: _reachAhead,
                    onReachedEnd: () =>
                        unawaited(context.read<PluginCatalog>().searchMore()),
                    child: UnifiedResultsView(
                      results: results,
                      contentType: _filter.contentType,
                      titleDisplay: context
                          .select<TitleDisplayController, TitleDisplay>(
                            (titles) => titles.mode,
                          ),
                      onSeeAll: (type) => _selectFilter(_Filter.of(type)),
                      // A computer has no source picker, so [SearchFilters]
                      // here never narrows to the empty set of sources —
                      // there is nothing for this screen to offer that state
                      // for.
                      noSourcesSelected: false,
                      onSelectAllSources: () {},
                      noMatchesMessage: 'Nothing matches "${_query.trim()}".',
                      footerSlivers: [
                        // See `ExploreScreen`'s identical footer and its own
                        // comment on why a button, not only the scroll watch,
                        // is needed here.
                        if (loadingMore || hasMore)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                gutter,
                                AppSpace.md,
                                gutter,
                                0,
                              ),
                              child: Center(
                                child: loadingMore
                                    ? const AdaptiveSpinner(size: 18)
                                    : AppButton(
                                        label: 'Load more',
                                        variant: AppButtonVariant.secondary,
                                        onPressed: () => unawaited(
                                          context
                                              .read<PluginCatalog>()
                                              .searchMore(),
                                        ),
                                      ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Narrows the result types, the way music apps narrow a search.
///
/// Selection is a raised surface and a step up in type contrast rather than the
/// accent: the accent means "this is the live thing", and a filter is neither
/// live nor a thing (§8).
///
/// "A step up in contrast" rather than "brighter", because the direction is not
/// the same on both grounds — the selected pill moves away from the page in
/// whichever direction the ground has left, which is lighter on the dark canvas
/// and darker on the light one. What is constant, and what the reader is
/// actually reading, is the gap between the selected chip and the rest.
class _FilterBar extends StatelessWidget {
  const _FilterBar({required this.selected, required this.onSelect});

  final _Filter selected;
  final ValueChanged<_Filter> onSelect;

  @override
  Widget build(BuildContext context) {
    // [AppTouch.minTarget] rather than a constant, so the desktop keeps the
    // 32 a cursor needs and only a touchscreen pays the extra twelve points.
    return SizedBox(
      height: AppTouch.minTarget,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _Filter.values.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpace.xs),
        itemBuilder: (context, index) {
          final filter = _Filter.values[index];
          final active = filter == selected;
          final music = context.music;

          return Semantics(
            button: true,
            selected: active,
            label: filter.label,
            excludeSemantics: true,
            child: Pressable(
              onTap: () => onSelect(filter),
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
                  filter.label,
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

/// What the screen shows before anything has been typed: recent searches, then
/// a shelf per plugin that publishes a catalogue.
///
/// Both are optional and either can be empty on its own — a fresh install has
/// no recents, and a computer with no plugins enabled has no shelves — so this
/// falls back to the plain empty state only when neither has anything to show.
class _Idle extends StatelessWidget {
  const _Idle({
    required this.recents,
    required this.onSelectRecent,
    required this.onClearRecents,
    required this.browsablePlugins,
  });

  final List<String> recents;
  final ValueChanged<String> onSelectRecent;
  final VoidCallback onClearRecents;

  /// Every plugin library whose catalogue can be offered as a shelf. Composed
  /// once by [SearchScreenState] rather than asked for here, for the same
  /// reason `ExploreScreen._Browse.browsablePlugins` always has been.
  final List<MusicLibrary> browsablePlugins;

  @override
  Widget build(BuildContext context) {
    // Watched rather than selected: this is the one place the shelves below
    // actually change, and [PluginCatalog] notifies every time a browse
    // finishes on any plugin, not only this widget's own.
    final catalog = context.watch<PluginCatalog>();
    final store = context.read<LibraryStore>();

    // Turns a plugin's own ranked track ids into the albums they belong to,
    // in that same order, each album kept only at its first appearance. See
    // `ExploreScreen._Browse.albumsFor`, which this is a copy of.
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

    final newAlbums = {
      for (final library in browsablePlugins)
        library.id: albumsFor(catalog.newReleaseTrackIds(library.pluginId!)),
    };
    final trendingAlbums = {
      for (final library in browsablePlugins)
        library.id: albumsFor(catalog.trendingTrackIds(library.pluginId!)),
    };
    final hasShelves =
        newAlbums.values.any((a) => a.isNotEmpty) ||
        trendingAlbums.values.any((a) => a.isNotEmpty);

    if (recents.isEmpty && !hasShelves) {
      return const EmptyState(
        headline: 'FIND\nANYTHING.',
        message: 'Search your library and anything a plugin can reach.',
      );
    }

    final gutter = Layout.gutter(Layout.of(context));
    final headerPadding = EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs);
    final rowPadding = EdgeInsets.symmetric(horizontal: gutter - AppSpace.xs);
    const shelfGap = SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl));

    return CustomScrollView(
      slivers: [
        if (recents.isNotEmpty) ...[
          SliverPadding(
            padding: headerPadding,
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Recent searches',
                count: recents.length,
                actionLabel: 'Clear',
                onAction: onClearRecents,
                expressive: false,
              ),
            ),
          ),
          SliverPadding(
            padding: rowPadding,
            sliver: SliverList.builder(
              itemCount: recents.length,
              itemBuilder: (context, index) {
                final term = recents[index];
                return _RecentRow(
                  term: term,
                  onTap: () => onSelectRecent(term),
                );
              },
            ),
          ),
          shelfGap,
        ],
        // Two shelves per plugin that publishes a catalogue — its own real
        // new-releases feed and its own real popular/trending feed, each
        // asked for exactly as it is. See [PluginCatalog.newReleaseTrackIds]
        // and [PluginCatalog.trendingTrackIds], and `ExploreScreen._Browse`'s
        // identical pair of shelves, which these mirror minus the "See all"
        // action — that opens `LibraryDetailScreen`, which is not wired up
        // on the desktop shell.
        for (final library in browsablePlugins) ...[
          if (newAlbums[library.id]?.isNotEmpty ?? false) ...[
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'New from ${library.name}',
                  count: newAlbums[library.id]!.length,
                  expressive: false,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: MediaShelf(
                itemCount: newAlbums[library.id]!.length,
                padding: EdgeInsets.symmetric(horizontal: gutter),
                itemBuilder: (context, index, width) {
                  final album = newAlbums[library.id]![index];
                  return AlbumTile(
                    album: album,
                    width: width,
                    onTap: () => AppNavigator.openAlbum(context, album),
                    like: AlbumLikeButton(album: album),
                  );
                },
              ),
            ),
            shelfGap,
          ],
          if (trendingAlbums[library.id]?.isNotEmpty ?? false) ...[
            SliverPadding(
              padding: headerPadding,
              sliver: SliverToBoxAdapter(
                child: SectionHeader(
                  title: 'Trending on ${library.name}',
                  count: trendingAlbums[library.id]!.length,
                  expressive: false,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: MediaShelf(
                itemCount: trendingAlbums[library.id]!.length,
                padding: EdgeInsets.symmetric(horizontal: gutter),
                itemBuilder: (context, index, width) {
                  final album = trendingAlbums[library.id]![index];
                  return AlbumTile(
                    album: album,
                    width: width,
                    onTap: () => AppNavigator.openAlbum(context, album),
                    like: AlbumLikeButton(album: album),
                  );
                },
              ),
            ),
            shelfGap,
          ],
        ],
        SliverToBoxAdapter(
          child: SizedBox(height: listBottomPadding(context).bottom),
        ),
      ],
    );
  }
}

/// One entry in the recent-searches list.
class _RecentRow extends StatelessWidget {
  const _RecentRow({required this.term, required this.onTap});

  final String term;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Search for $term',
      excludeSemantics: true,
      child: Pressable(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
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
  }
}
