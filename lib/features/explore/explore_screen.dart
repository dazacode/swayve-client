import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/models/collections.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import '../library/like_actions.dart';
import '../library/track_list_view.dart';
import '../player/play_actions.dart';

/// Everything this player currently has permission to listen to.
///
/// Explore answers one question — *what music can I reach right now* — and the
/// answer is a list of **libraries**, not a list of computers. A library is
/// somewhere music lives: this phone, a machine in the next room, a friend who
/// has let you in. Nothing on this screen says host, port, protocol or path,
/// because none of those are things anybody chooses music with.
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

/// Which kind of result the reader wants to see. The same four the desktop
/// offers, because narrowing a search is not a per-platform idea.
enum _Filter {
  all('All'),
  songs('Songs'),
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
  List<String> _recents = const [];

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
          '${device.id}/${device.name}/${device.trackCount}/'
              '${mobile.linkFor(device.id).name}/${device.grant.hasExpired()}',
      ].join('|'),
    );
    // Read, not watched: the subscription above is what decides when this
    // rebuilds, and everything below is derived from the same controller in
    // the same frame.
    final mobile = context.read<MobileController>();

    // The track list is the cheapest honest signal that the library changed.
    // `registerPlay` leaves it identical, so playing a result does not re-run
    // the search that found it, and does not recompute the genres either.
    final source = context.select<LibraryStore, List<Track>>((s) => s.tracks);

    final hasQuery = _query.trim().isNotEmpty;
    final results = hasQuery ? _search(source) : const SearchResults.empty();
    final showRecents = !hasQuery && _focus.hasFocus && _recents.isNotEmpty;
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
          Expanded(
            child: hasQuery
                ? (results.isEmpty
                    ? EmptyState(
                        headline: 'NO\nMATCHES.',
                        message: 'Nothing you can reach right now matches '
                            '"${_query.trim()}".',
                      )
                    : _Results(
                        results: results,
                        filter: _filter,
                        groups: _groupBySource(results.tracks, mobile),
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
                        // moment: the rows, the reach line under them and the
                        // signature watched above all come from the same read.
                        libraries: mobile.libraries,
                        thisDevice: mobile.thisDeviceLibrary,
                        availableCount: mobile.availableTrackCount,
                        reachableCount: mobile.reachableLibraryCount,
                        genres: _genresOf(source),
                      ),
          ),
        ],
      ),
    );
  }

  /// Sorts the song results into runs, one per library they came from.
  ///
  /// Resolved from [Track.originDeviceId] rather than by asking
  /// `MobileController.libraryFor` per row, and the difference is not stylistic:
  /// composing a [MusicLibrary] counts that library's songs out of the mirror,
  /// so asking sixty times would walk the whole track table sixty times on
  /// every keystroke. The names are read once, from the same list the rows
  /// above are drawn from.
  List<_SourceGroup> _groupBySource(
    List<Track> tracks,
    MobileController mobile,
  ) {
    if (tracks.isEmpty) return const [];

    final libraries = mobile.libraries;
    final names = {for (final library in libraries) library.id: library.name};
    final order = {
      for (var i = 0; i < libraries.length; i++) libraries[i].id: i,
    };

    final buckets = <String, List<Track>>{};
    for (final track in tracks) {
      // Held here wins over held anywhere else: a downloaded copy plays with
      // every computer in the house switched off, and that is the one thing
      // worth saying about where a song is.
      final id = track.isPlayableOffline
          ? MusicLibrary.thisDeviceId
          : (mobile.deviceForTrack(track)?.id ?? _unknownSource);
      buckets.putIfAbsent(id, () => <Track>[]).add(track);
    }

    final ids = buckets.keys.toList()
      // In the order Explore lists the libraries themselves — this phone first
      // — so the results read in the same order as the sources above them.
      // Anything whose computer this phone has forgotten sorts last.
      ..sort((a, b) {
        final rankA = order[a] ?? libraries.length;
        final rankB = order[b] ?? libraries.length;
        return rankA.compareTo(rankB);
      });

    return [
      for (final id in ids)
        _SourceGroup(
          // "Not connected" rather than a device id: the row is still worth
          // showing — the song is in the library and it is liked or listed —
          // and there is no name left to offer for it.
          label: names[id] ?? 'Not connected',
          tracks: buckets[id]!,
        ),
    ];
  }
}

/// The bucket for songs whose computer this phone no longer knows.
const _unknownSource = '';

/// One run of song results, and the library they came from.
class _SourceGroup {
  const _SourceGroup({required this.label, required this.tracks});

  final String label;
  final List<Track> tracks;
}

/// Narrows the result types, the way music apps narrow a search.
///
/// Selection is a raised surface and a step up in type contrast rather than the
/// accent: the accent means "this is the live thing", and a filter is neither
/// live nor a thing (§8).
class _FilterBar extends StatelessWidget {
  const _FilterBar({required this.selected, required this.onSelect});

  final _Filter selected;
  final ValueChanged<_Filter> onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      // The full touch minimum. This row only exists on the phone, and a 32pt
      // pill is exactly the size of target a thumb misses.
      height: AppSizes.minTouchTarget,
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
            child: GestureDetector(
              onTap: () => onSelect(filter),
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

/// What Explore shows when nothing has been typed: the sources, then the ways
/// into what is on them.
///
/// Deliberately one scroll view rather than a screen of panels. The libraries
/// are a run of rows, the sections below are runs of artwork, and what
/// separates them is space and a small label — no cards, no tiles the same size
/// as one another, nothing boxed.
class _Browse extends StatelessWidget {
  const _Browse({
    required this.libraries,
    required this.thisDevice,
    required this.availableCount,
    required this.reachableCount,
    required this.genres,
  });

  final List<MusicLibrary> libraries;

  /// This phone's own music. Always the first entry in [libraries] as well —
  /// held separately so the reach block below can count it without indexing
  /// into a list on the assumption that it is.
  final MusicLibrary thisDevice;

  /// How many songs this player can start right now, from anywhere.
  final int availableCount;

  /// How many libraries are answering, this phone among them. Counted by the
  /// controller rather than assembled here, so that the Library tab's own
  /// "Libraries" figure and this sentence cannot disagree about one moment.
  final int reachableCount;

  final List<({String label, int count})> genres;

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
    final artists =
        context.select<LibraryStore, List<Artist>>((store) => store.artists);

    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: headerPadding,
          sliver: SliverToBoxAdapter(
            child: SectionHeader(
              title: 'Your libraries',
              count: libraries.length,
              expressive: false,
            ),
          ),
        ),
        SliverPadding(
          padding: rowPadding,
          sliver: SliverList.builder(
            itemCount: libraries.length,
            itemBuilder: (context, index) {
              final library = libraries[index];
              return LibraryRow(
                key: ValueKey(library.id),
                library: library,
                onTap: () => AppNavigator.openLibraryDetail(context, library),
              );
            },
          ),
        ),
        SliverPadding(
          padding: rowPadding,
          sliver: const SliverToBoxAdapter(child: _ConnectRow()),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(gutter, AppSpace.md, gutter, 0),
          sliver: SliverToBoxAdapter(
            child: _Reach(
              thisDevice: thisDevice,
              availableCount: availableCount,
              reachableCount: reachableCount,
              // One library means this phone on its own, and "across 1 library"
              // is a sentence about nothing.
              showReach: libraries.length > 1,
            ),
          ),
        ),
        if (recent.isNotEmpty) ...[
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
        if (artists.isNotEmpty) ...[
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
        if (genres.isNotEmpty) ...[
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
        SliverToBoxAdapter(
          child: SizedBox(height: listBottomPadding(context).bottom),
        ),
      ],
    );
  }

  /// The space between two sections. Space is the separator in this design —
  /// there is no rule and no card edge to do it instead.
  static const _sectionGap =
      SliverToBoxAdapter(child: SizedBox(height: AppSpace.xl));
}

/// One source of music, as a row.
///
/// Public because the way a library describes its own state is Explore's
/// vocabulary rather than this row's: the library detail page reads
/// [LibraryRow.toneFor] for the heading of the page this row opens, so one
/// library can never wear two different colours for one word across the two
/// screens.
///
/// A library that cannot be reached still shows its name and its size. That is
/// what [MusicLibrary.trackCount] is cached for: a source that forgets how big
/// it is the moment a laptop lid closes reads as broken, where one that says
/// "Offline · Last connected 2 hr ago" reads as away.
class LibraryRow extends StatelessWidget {
  const LibraryRow({
    required this.library,
    required this.onTap,
    super.key,
  });

  final MusicLibrary library;
  final VoidCallback onTap;

  static const _tile = AppSizes.rowArtwork;

  /// What kind of thing this is, as a glyph. Shape rather than a type label
  /// (§5): a phone, a computer, a person.
  static IconData iconFor(MusicLibrary library) => switch (library.kind) {
        LibraryKind.thisDevice => Icons.smartphone_rounded,
        LibraryKind.myComputer => Icons.computer_rounded,
        LibraryKind.sharedLibrary => Icons.person_rounded,
      };

  /// How the state should read.
  ///
  /// Never colour alone — the word comes from [MusicLibrary.statusLabel] and
  /// this only decides which of the five tones carries it. Offline is
  /// [StatusTone.neutral] deliberately: a computer that is asleep is the
  /// ordinary state of a machine you are not standing next to, and painting it
  /// as a fault would put an alarm on this screen every time somebody left the
  /// house.
  static StatusTone toneFor(MusicLibrary library) {
    if (library.grant.hasExpired()) return StatusTone.caution;
    if (library.needsUpdate) return StatusTone.caution;
    if (library.isSearching) return StatusTone.active;
    return library.isReachable ? StatusTone.positive : StatusTone.neutral;
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final count = pluralize(library.trackCount, 'song');
    final seen = library.lastConnectedAt;

    return Semantics(
      button: true,
      label: '${library.name}, ${library.statusLabel}, $count',
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppSizes.minTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xs),
            child: Row(
              children: [
                Container(
                  width: _tile,
                  height: _tile,
                  decoration: BoxDecoration(
                    color: music.surfaceRaised,
                    borderRadius: ArtworkShape.collection.radius(_tile),
                  ),
                  child: Icon(
                    iconFor(library),
                    size: 20,
                    // Full-strength ink for a library that can serve music, and
                    // the disabled step for one that cannot — the same
                    // distinction the word beside it is making, said twice so
                    // that neither is carrying it alone.
                    color: library.isReachable
                        ? music.textPrimary
                        : music.textDisabled,
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        library.name,
                        style: AppType.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: AppSpace.xxs),
                      Row(
                        children: [
                          Flexible(
                            child: StatusLabel(
                              library.statusLabel,
                              tone: toneFor(library),
                            ),
                          ),
                          // Written out rather than hoisted into a bool: the
                          // null check has to be in the condition itself for
                          // [seen] to be readable inside the branch.
                          if (!library.isReachable && seen != null) ...[
                            const SizedBox(width: AppSpace.xs),
                            Flexible(
                              child: Text(
                                '· Last connected '
                                '${formatRelativeTime(seen).toLowerCase()}',
                                style: AppType.caption.copyWith(
                                  color: music.textDisabled,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Text(
                  count,
                  style: AppType.metadata.copyWith(color: music.textSecondary),
                ),
                const SizedBox(width: AppSpace.xxs),
                Icon(Icons.chevron_right_rounded,
                    size: 20, color: music.textDisabled),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The way to add a source, at the end of the run of sources.
///
/// A row rather than a button, and last rather than first, because that is what
/// it is: one more entry in the list of libraries — the one that does not exist
/// yet. Drawn in the accent because it is the only thing on this screen that
/// makes something new.
class _ConnectRow extends StatelessWidget {
  const _ConnectRow();

  static const _tile = AppSizes.rowArtwork;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      button: true,
      label: 'Connect a library',
      onTap: () => AppNavigator.openPairing(context),
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => AppNavigator.openPairing(context),
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppSizes.minTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xs),
            child: Row(
              children: [
                SizedBox(
                  width: _tile,
                  height: _tile,
                  child: Icon(
                    Icons.add_rounded,
                    size: 22,
                    color: music.accent,
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    'Connect a library',
                    style: AppType.title.copyWith(color: music.accent),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What this player can reach, said as a reach rather than as a shortfall.
///
/// The interface used to count what was *missing* — "412 songs not available
/// right now" — which is a true sentence that describes the product as broken.
/// Music on a computer that is asleep has not failed; it is simply somewhere
/// else, and the number worth putting on screen is how much can be played this
/// second (§11).
class _Reach extends StatelessWidget {
  const _Reach({
    required this.thisDevice,
    required this.availableCount,
    required this.reachableCount,
    required this.showReach,
  });

  final MusicLibrary thisDevice;
  final int availableCount;

  /// Libraries answering right now, this phone included — the number every
  /// "across N libraries" sentence in the product counts.
  final int reachableCount;

  final bool showReach;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // The shared word for the figure, not this screen's own. The phone's
        // name is above, on its own row in the list of libraries, where it
        // names a *place*; this line counts what is held, and that count is
        // called the same thing on Home, on Library and in Settings (§45).
        _Line(
          label: Availability.onDevice,
          value: pluralize(thisDevice.trackCount, 'song'),
        ),
        if (showReach) ...[
          const SizedBox(height: AppSpace.xxs),
          _Line(
            label: 'Available now',
            value: '${pluralize(availableCount, 'song')} across '
                '${pluralize(reachableCount, 'library', 'libraries')}',
          ),
        ],
      ],
    );
  }
}

/// One line of the reach block: a quiet name and the figure it belongs to.
class _Line extends StatelessWidget {
  const _Line({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Semantics(
      label: '$label, $value',
      excludeSemantics: true,
      child: Row(
        // Centred rather than baseline-aligned: both halves are set in the same
        // style, so the two agree anyway, and a baseline row with an `Expanded`
        // in it is a constraint nobody reading this later should have to check.
        children: [
          Expanded(
            child: Text(
              label,
              style: AppType.metadata.copyWith(color: music.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: AppSpace.sm),
          Text(
            value,
            style: AppType.metadata.copyWith(color: music.textPrimary),
          ),
        ],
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
          constraints: const BoxConstraints(
            minHeight: AppSizes.minTouchTarget,
          ),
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
                Icon(Icons.chevron_right_rounded,
                    size: 18, color: music.textDisabled),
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
    required this.groups,
  });

  final SearchResults results;
  final _Filter filter;
  final List<_SourceGroup> groups;

  bool _shows(_Filter section) => filter == _Filter.all || filter == section;

  @override
  Widget build(BuildContext context) {
    final showArtists = _shows(_Filter.artists) && results.artists.isNotEmpty;
    final showAlbums = _shows(_Filter.albums) && results.albums.isNotEmpty;
    final showTracks = _shows(_Filter.songs) && groups.isNotEmpty;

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
          SliverPadding(
            padding: headerPadding,
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Artists',
                count: results.artists.length,
                expressive: false,
              ),
            ),
          ),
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
          SliverPadding(
            padding: headerPadding,
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Albums',
                count: results.albums.length,
                expressive: false,
              ),
            ),
          ),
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
        SliverToBoxAdapter(
          child: SizedBox(height: listBottomPadding(context).bottom),
        ),
      ],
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
            if (like != null) ...[
              const SizedBox(width: AppSpace.xxs),
              like!,
            ],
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
    final tracks = source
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
