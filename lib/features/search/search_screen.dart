import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';

/// Which kind of result the user wants to see.
enum _Filter {
  all('All'),
  songs('Songs'),
  albums('Albums'),
  artists('Artists');

  const _Filter(this.label);
  final String label;
}

/// Offline search across songs, albums and artists.
///
/// Everything it searches is already on the device, so results appear as you
/// type with no network involved.
///
/// Utility register throughout: graphic section labels over runs of rows, and
/// nothing wrapped in a card. A search result is a way through to something
/// else, and dressing each one up as an object slows down the only thing this
/// screen is for.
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

  final _controller = TextEditingController();
  final _focus = FocusNode();

  Timer? _pending;
  String _query = '';
  _Filter _filter = _Filter.all;
  List<String> _recents = const [];

  // The last search and what produced it.
  //
  // `search` walks every track, album and artist in the library, and it was
  // being re-run on every build — which on this screen means on every
  // keystroke, every filter tap, and every notification from anything the page
  // happens to listen to. It now runs when the query changes or the library is
  // reloaded, and at no other time.
  SearchResults? _results;
  String? _resultsFor;
  List<Track>? _resultsFrom;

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
      setState(() => _query = value);
      return;
    }
    _pending = Timer(_settle, () {
      if (!mounted || _query == value) return;
      setState(() => _query = value);
    });
  }

  /// A term chosen from the recents list — deliberate, so it runs immediately.
  void _runSearch(String term) {
    _pending?.cancel();
    _controller.text = term;
    _controller.selection =
        TextSelection.collapsed(offset: _controller.text.length);
    setState(() => _query = term);
    _remember(term);
  }

  void _submit(String value) {
    _pending?.cancel();
    setState(() => _query = value);
    _remember(value);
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

  @override
  Widget build(BuildContext context) {
    // The track list is the cheapest honest signal that the library changed.
    // `registerPlay` leaves it identical, so playing a result does not re-run
    // the search that found it.
    final source = context.select<LibraryStore, List<Track>>((s) => s.tracks);
    final results = _search(source);
    final hasQuery = _query.trim().isNotEmpty;
    final gutter = Layout.gutter(Layout.of(context));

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
          if (hasQuery && !results.isEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.md),
              child: _FilterBar(
                selected: _filter,
                onSelect: (next) => setState(() => _filter = next),
              ),
            ),
          Expanded(
            child: !hasQuery
                ? _RecentSearches(
                    recents: _recents,
                    onSelect: _runSearch,
                    onClear: _clearRecents,
                  )
                : results.isEmpty
                    ? EmptyState(
                        headline: 'NO\nMATCHES.',
                        message:
                            'Nothing in your library matches "${_query.trim()}".',
                      )
                    : _Results(results: results, filter: _filter),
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
    // The row height for a pill control, same as `SettingsChip`'s own
    // `minHeight: AppSpace.xl` — not a new number, the existing one for this
    // exact shape (§8's pill-carries-meaning case) read as a fixed height
    // instead of a constraint, because this row scrolls horizontally rather
    // than stacking.
    return SizedBox(
      height: AppSpace.xl,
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
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onSelect(filter),
                behavior: HitTestBehavior.opaque,
                child: AnimatedContainer(
                  duration: AppMotion.of(context, AppMotion.fast),
                  alignment: Alignment.center,
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpace.md),
                  decoration: BoxDecoration(
                    color: active
                        ? music.surfaceRaised
                        : const Color(0x00000000),
                    borderRadius: AppRadii.allPill,
                    border: Border.all(
                      color:
                          active ? music.dividerStrong : music.divider,
                    ),
                  ),
                  child: Text(
                    filter.label,
                    style: AppType.control.copyWith(
                      color: active
                          ? music.textPrimary
                          : music.textSecondary,
                    ),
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

class _Results extends StatelessWidget {
  const _Results({required this.results, required this.filter});

  final SearchResults results;
  final _Filter filter;

  bool _shows(_Filter section) => filter == _Filter.all || filter == section;

  @override
  Widget build(BuildContext context) {
    final showArtists = _shows(_Filter.artists) && results.artists.isNotEmpty;
    final showAlbums = _shows(_Filter.albums) && results.albums.isNotEmpty;
    final showTracks = _shows(_Filter.songs) && results.tracks.isNotEmpty;

    if (!showArtists && !showAlbums && !showTracks) {
      return const EmptyState(
        headline: 'NOT IN\nTHIS FILTER.',
        message: 'There are matches, but not in this category. Try "All".',
      );
    }

    final gutter = Layout.gutter(Layout.of(context));
    final headerPadding = EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.xs);
    final rowPadding = EdgeInsets.symmetric(horizontal: gutter - AppSpace.xs);

    return CustomScrollView(
      slivers: [
        if (showArtists) ...[
          _label('Artists', results.artists.length, headerPadding),
          SliverPadding(
            padding: rowPadding,
            sliver: SliverList.builder(
              itemCount: results.artists.length,
              itemBuilder: (context, index) {
                final artist = results.artists[index];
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
          _label('Albums', results.albums.length, headerPadding),
          SliverPadding(
            padding: rowPadding,
            sliver: SliverList.builder(
              itemCount: results.albums.length,
              itemBuilder: (context, index) {
                final album = results.albums[index];
                return _ResultRow(
                  key: ValueKey('album:${album.key}'),
                  title: album.name,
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
        if (showTracks) ...[
          _label('Songs', results.tracks.length, headerPadding),
          SliverPadding(
            padding: rowPadding,
            sliver: TrackListSliver(
              tracks: results.tracks,
              queueTitle: 'Search results',
            ),
          ),
        ],
        SliverToBoxAdapter(
          child: SizedBox(
            height: listBottomPadding(
              context,
              extra: AppSizes.miniPlayerHeight,
            ).bottom,
          ),
        ),
      ],
    );
  }

  /// `SONGS / 8`. The label alone, with no title above it: in a dense listing a
  /// section is a divider between two runs of rows, not a place you arrived at.
  static Widget _label(String title, int count, EdgeInsets padding) {
    return SliverPadding(
      padding: padding,
      sliver: SliverToBoxAdapter(
        child: SectionHeader(
          title: title,
          count: count,
          expressive: false,
        ),
      ),
    );
  }
}

/// What the screen shows before anything has been typed.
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
    if (recents.isEmpty) {
      return const EmptyState(
        headline: 'FIND\nANYTHING.',
        message: 'Search your songs, albums and artists. Works without an '
            'internet connection.',
      );
    }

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
            listBottomPadding(context, extra: AppSizes.miniPlayerHeight).bottom,
          ),
          sliver: SliverList.builder(
            itemCount: recents.length,
            itemBuilder: (context, index) {
              final term = recents[index];
              return Semantics(
                button: true,
                label: 'Search for $term',
                excludeSemantics: true,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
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
class _ResultRow extends StatefulWidget {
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
  State<_ResultRow> createState() => _ResultRowState();
}

class _ResultRowState extends State<_ResultRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    // The row is one node and the heart is a second, for the reason spelled out
    // on [AlbumTile]: an excluded node swallows its children's own labels and
    // actions, and the heart on a search result has no other route — there is
    // no overflow menu on these rows and no long-press behind them. So the
    // node covers the cover and the two lines, and the controls stand beside
    // it, which is the arrangement [MusicTrackRow] already uses.
    final body = Semantics(
      button: true,
      label: '${widget.title}, ${widget.subtitle}',
      onTap: widget.onTap,
      excludeSemantics: true,
      child: Row(
        children: [
          MusicArtwork(
            size: AppSizes.rowArtwork,
            shape: widget.shape,
            path: widget.artworkPath,
            label: widget.title,
          ),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.title,
                  style: AppType.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  widget.subtitle,
                  // The second line of a result row is what it belongs to, not
                  // what was searched for, so it takes the secondary step
                  // rather than inheriting the primary ink the title above it
                  // now gets.
                  style: AppType.metadata.copyWith(
                    color: music.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        // The row's semantics are [body]'s. Left in, this detector would add a
        // second tappable node with no label wrapped around the labelled one.
        excludeFromSemantics: true,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.instant),
          decoration: BoxDecoration(
            color: _hovered ? music.rowHover : const Color(0x00000000),
            borderRadius: AppRadii.allSmall,
          ),
          padding: const EdgeInsets.all(AppSpace.xs),
          child: Row(
            children: [
              Expanded(child: body),
              if (widget.like != null) ...[
                const SizedBox(width: AppSpace.xxs),
                widget.like!,
              ],
              // Kept even beside the heart: it is what says the row opens
              // something, and a row whose only trailing mark is a control
              // reads as a control rather than as a destination.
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
