import 'dart:async';

// One symbol, and it is not reachable any other way. `CustomSemanticsAction`
// lives in the semantics library and neither `package:flutter/widgets.dart`
// nor `material_ui` re-exports it, so the narrow import is the price of
// putting a rotor action on a row — see [LibraryRow.build].
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/database/app_database.dart';
import '../../core/models/collections.dart';
import '../../core/models/music_library.dart';
import '../../core/models/track.dart';
import '../../core/plugins/plugin_catalog.dart';
import '../../core/services/library_store.dart';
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
    _controller.selection =
        TextSelection.collapsed(offset: _controller.text.length);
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

    // Assembled here rather than in the empty state, which would otherwise be
    // four nested conditionals deep in a widget tree.
    final noMatches = 'Nothing you can reach right now matches '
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
          if (hasQuery &&
              (_pluginsAnswering || _pluginFailures.isNotEmpty || _pluginsPartial))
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
                        groups: _groupBySource(
                          results.tracks,
                          mobile,
                          libraries,
                        ),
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
                        // moment: the rows, the reach line under them and the
                        // signature watched above all come from the same read.
                        libraries: visible,
                        hidden: hidden,
                        thisDevice: mobile.thisDeviceLibrary,
                        availableCount: mobile.availableTrackCount,
                        reachableCount: mobile.reachableLibraryCount,
                        genres: _genresOf(source),
                        // The controller itself, for the two actions the rows
                        // carry. The figures above are still snapshots taken in
                        // this frame — what this adds is somewhere for a tap to
                        // land, not a second source of truth for what is drawn.
                        mobile: mobile,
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

  /// Sorts the song results into runs, one per library they came from.
  ///
  /// Resolved from [Track.originDeviceId] rather than by asking
  /// `MobileController.libraryFor` per row, and the difference is not stylistic:
  /// composing a [MusicLibrary] counts that library's songs out of the mirror,
  /// so asking sixty times would walk the whole track table sixty times on
  /// every keystroke.
  ///
  /// [libraries] is handed in rather than fetched, and that is the same
  /// argument one level up: composing the list is itself the expensive thing,
  /// and [build] has already done it for the rows. Taking it as a parameter
  /// makes the promise literal — these headings name the sources in the order
  /// the list above draws them, because it is that list.
  List<_SourceGroup> _groupBySource(
    List<Track> tracks,
    MobileController mobile,
    List<MusicLibrary> libraries,
  ) {
    if (tracks.isEmpty) return const [];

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
        : failures
            .map((f) => '${f.pluginName}: ${f.message}')
            .join(' ');

    return Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: AppType.caption.copyWith(color: music.textDisabled),
      ),
    );
  }
}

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
    required this.hidden,
    required this.thisDevice,
    required this.availableCount,
    required this.reachableCount,
    required this.genres,
    required this.mobile,
  });

  /// The libraries whose music is in the lists below. Hidden ones are not
  /// among them — that is what hiding one does — and they are listed again,
  /// quietly, at the foot of the section.
  final List<MusicLibrary> libraries;

  /// The libraries somebody has tidied out of the way.
  ///
  /// Never allowed to be simply absent. A library that could be hidden and then
  /// not found again is a pairing quietly lost, and "where did my friend's
  /// music go" is a question this screen has to be able to answer without
  /// anybody going to Settings to look for it.
  final List<MusicLibrary> hidden;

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

  /// Where a hide or a show lands. Everything drawn is a snapshot passed in
  /// above; this is only what the rows act on.
  final MobileController mobile;

  /// Why the shelves below might have nothing on them, in the same words the
  /// search's own empty state uses.
  String get _hiddenNote =>
      _ExploreScreenState._hiddenSentence(hidden.length, what: 'listed here');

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
                // Never for this phone. It is the one source that cannot go
                // away, and an app that offered to take your own downloads out
                // of your own lists would be offering to break itself.
                //
                // Both directions, though this list only ever holds visible
                // libraries today. The row decides which way to word itself
                // from `library.hidden`, so the callback has to be able to go
                // the other way — anything less would put a "Show" item on a
                // menu that hides.
                onHide: library.isOnThisDevice
                    ? null
                    : () => library.hidden
                        ? showLibrary(context, mobile, library)
                        : hideLibrary(context, mobile, library),
              );
            },
          ),
        ),
        SliverPadding(
          padding: rowPadding,
          sliver: const SliverToBoxAdapter(child: _ConnectRow()),
        ),
        if (hidden.isNotEmpty) ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              AppSpace.lg,
              gutter,
              AppSpace.xs,
            ),
            sliver: SliverToBoxAdapter(
              child: SectionHeader(
                title: 'Hidden',
                count: hidden.length,
                expressive: false,
              ),
            ),
          ),
          SliverPadding(
            padding: rowPadding,
            sliver: SliverList.builder(
              itemCount: hidden.length,
              itemBuilder: (context, index) {
                final library = hidden[index];
                return _HiddenLibraryRow(
                  key: ValueKey('hidden:${library.id}'),
                  library: library,
                  // The same destination a visible row goes to. A hidden
                  // library is still a library — it has a name, a size, a
                  // state, songs and downloads — and a row whose only possible
                  // outcome was un-hiding it was the one entry in this screen
                  // that could not be opened.
                  onOpen: () => AppNavigator.openLibraryDetail(context, library),
                  onShow: () => showLibrary(context, mobile, library),
                );
              },
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(gutter, AppSpace.xs, gutter, 0),
            sliver: SliverToBoxAdapter(
              // The sentence this whole feature turns on, put where somebody
              // is looking at the consequence of having used it.
              child: Text(
                'Hidden libraries stay connected and their songs still play. '
                'Anything downloaded or liked from them is still yours.',
                style: AppType.caption.copyWith(
                  color: context.music.textDisabled,
                ),
              ),
            ),
          ),
        ],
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
              // Both of the figures above exclude hidden libraries, so somebody
              // who has just hidden one watches a total drop. Naming the reason
              // is the difference between an explained number and a wrong one.
              hiddenCount: hidden.length,
            ),
          ),
        ),
        // Nothing to browse *and* something hidden. The two shelves below and
        // the genre rows under them are all drawn from the listed music, so
        // when every one of them is empty the reason may well be the group
        // above — and a screen that goes quiet without saying why reads as a
        // screen with nothing on it.
        if (recent.isEmpty &&
            artists.isEmpty &&
            genres.isEmpty &&
            hidden.isNotEmpty)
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
    this.onHide,
    super.key,
  });

  final MusicLibrary library;
  final VoidCallback onTap;

  /// Changes whether this library's music is in the browsing lists. Null where
  /// there is nothing to offer — this phone's own row, which can never be
  /// hidden.
  ///
  /// Named for the direction it is nearly always going, but it is the whole
  /// switch rather than one throw of it: the menu below words itself from
  /// [MusicLibrary.hidden], so a caller that hands this row a hidden library
  /// has to hand it the callback that puts the library back. The row is public
  /// and the two other screens carrying this action already branch that way;
  /// hard-coding one direction here is how a row ends up offering "Hide" for
  /// something that is already hidden.
  ///
  /// Reached by a long press rather than by a control on the row, and that is
  /// the platform's answer rather than a way of saving 24pt. A trailing button
  /// beside the chevron would put a second target inside a row whose whole job
  /// is to be tapped, on a screen where the primary act is *opening* a library;
  /// iOS has one gesture for "what else can I do with this thing", and it is
  /// this one. Nothing depends on somebody discovering it: the library's own
  /// page carries the same action in its overflow, and the muted Hidden group
  /// at the foot of the list is how anything comes back.
  final VoidCallback? onHide;

  static const _tile = AppSizes.rowArtwork;

  /// What kind of thing this is, as a glyph. Shape rather than a type label
  /// (§5): a phone, a computer, a person.
  static IconData iconFor(MusicLibrary library) => switch (library.kind) {
        LibraryKind.thisDevice => Icons.smartphone_rounded,
        LibraryKind.myComputer => Icons.computer_rounded,
        LibraryKind.sharedLibrary => Icons.person_rounded,
        // A globe rather than a puzzle piece. The other three name a *place*
        // the music is — in your hand, in the next room, at somebody's house —
        // and the place this music is happens to be the internet. A plugin
        // glyph would name the mechanism instead, which is the one thing about
        // this row nobody chooses music by.
        LibraryKind.pluginSource => Icons.public_rounded,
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
      // The hint is not padding. A row that announces itself as a button and
      // says nothing else reads as a row with exactly one thing behind it, and
      // the whole of hiding lives behind a gesture nobody can see.
      label: '${library.name}, ${library.statusLabel}, $count'
          '${onHide == null ? '' : '. More actions available'}',
      onTap: onTap,
      // Kept, and not sufficient on its own. TalkBack does surface
      // `SemanticsAction.longPress` as an action, so this is what an Android
      // reader finds — but Flutter's iOS bridge has no mapping for it, and iOS
      // is where this app mostly ships. Left in rather than replaced, because
      // dropping it would take the action away from the platform that does
      // understand it in order to give it to the one that does not.
      onLongPress: onHide == null ? null : () => _menu(context),
      // The half VoiceOver can reach. Custom actions land in the rotor, which
      // is the platform's own answer to "what else can I do with this thing" —
      // the same question the long press asks for a thumb.
      //
      // It opens the sheet rather than hiding on the spot, so that both
      // accessibility paths arrive where the sighted one does. The sheet's
      // subtitle is the sentence that makes this safe to agree to — that the
      // library stays connected and its downloads and likes stay put — and a
      // rotor entry that skipped it would be the one route in the app where
      // that promise is never read.
      customSemanticsActions: onHide == null
          ? null
          : {
              CustomSemanticsAction(
                label: library.hidden
                    ? 'Show ${library.name}'
                    : 'Hide ${library.name}',
              ): () => _menu(context),
            },
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onHide == null ? null : () => _menu(context),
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

  /// What else can be done with this library, on a long press.
  ///
  /// The subtitle is doing the most important work on this screen. Somebody
  /// about to hide a friend's library is, at that moment, wondering whether the
  /// four albums they downloaded from it are about to go with it — and the
  /// answer is no, in the sentence they read before they decide. That is why
  /// this is a menu rather than a bare toggle, and equally why there is no
  /// confirmation dialog behind it: the sentence has already been read, the
  /// act writes one flag, and the undo is waiting the second it lands.
  ///
  /// Worded from [MusicLibrary.hidden] rather than from where the row happens
  /// to be used. The library's own page and the sync screen's row both branch
  /// this way for the same action, and this row is public — so the wording
  /// belongs to the library's state, not to the one list that draws it today.
  Future<void> _menu(BuildContext context) async {
    final toggle = onHide;
    if (toggle == null) return;
    Haptics.press();

    final hidden = library.hidden;

    await showAdaptiveMenu(
      context,
      title: library.name,
      // Said first, and said as a word, for the same reason the library's own
      // page says it: hidden is the one thing about a library that is
      // invisible from the library itself, and the state beside it is still
      // its real one — Connected, Offline — so neither stands in for the other.
      message: [
        if (hidden) 'Hidden',
        library.statusLabel,
        pluralize(library.trackCount, 'song'),
      ].join(' · '),
      actions: [
        AdaptiveAction(
          label: hidden ? 'Show ${library.name}' : 'Hide ${library.name}',
          subtitle: hidden
              ? 'Puts its songs back into the lists you browse.'
              : 'Takes its songs out of the lists you browse. It stays '
                  'connected, and anything you downloaded or liked from it '
                  'stays on this phone.',
          icon:
              hidden ? Icons.visibility_rounded : Icons.visibility_off_rounded,
          onPressed: toggle,
        ),
      ],
    );
  }
}

/// One library somebody has tidied out of the way, in the muted group at the
/// foot of the list.
///
/// Quiet, and deliberately not dim in the way an unreachable row is dim. Those
/// two states look alike and mean opposite things: an offline library cannot
/// serve music, and a hidden one can — it is answering, its songs stream, and
/// the copies already on this phone play with or without it. So the row carries
/// its real state as well as the word "Hidden", and neither of them is drawn in
/// [StatusTone.caution]. Nothing is wrong here; somebody made a choice.
///
/// Tapping it opens it, exactly as tapping a visible row does, and **Show** is
/// a control of its own at the end of the row.
///
/// It used to be the other way round — the whole row was the un-hide — and the
/// cost of that was a page. A hidden library had no way in at all: it could not
/// be browsed, its songs could not be shuffled, and its downloads could not be
/// cleared from the one screen that is about it. Half of
/// `LibraryDetailScreen` was written for this state and was unreachable unless
/// somebody hid a library while standing on its page.
///
/// So tap opens and the explicit control unhides, which is also the rule
/// everywhere else in this list: a row is a way in, and what else can be done
/// with the thing is offered beside it. The way back is still one press and
/// still costs less than hiding did.
class _HiddenLibraryRow extends StatelessWidget {
  const _HiddenLibraryRow({
    required this.library,
    required this.onOpen,
    required this.onShow,
    super.key,
  });

  final MusicLibrary library;

  /// Opens the library's own page — the same destination a visible row has.
  final VoidCallback onOpen;

  /// Puts it back into the browsing lists.
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final count = pluralize(library.trackCount, 'song');

    // Two nodes rather than one, and the split is forced: `excludeSemantics`
    // swallows whatever is inside it, so a Show button drawn within this node
    // would not exist for a screen reader at all. The row describes itself and
    // the button describes itself, which is the same arrangement a search
    // result uses for its heart.
    final body = Semantics(
      button: true,
      label: '${library.name}, hidden, ${library.statusLabel}, $count',
      onTap: onOpen,
      excludeSemantics: true,
      child: Row(
        children: [
          Icon(
            LibraryRow.iconFor(library),
            size: 18,
            color: music.textDisabled,
          ),
          const SizedBox(width: AppSpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  library.name,
                  style: AppType.body.copyWith(color: music.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpace.xxs),
                Row(
                  children: [
                    // Neutral, and without the dot. A hidden library is not a
                    // degraded one, and a second coloured mark in this group
                    // would be arguing with the group's whole point — that it
                    // is quiet.
                    const StatusLabel(
                      'Hidden',
                      tone: StatusTone.neutral,
                      showDot: false,
                    ),
                    const SizedBox(width: AppSpace.xs),
                    // Its actual standing, still said out loud. This is the
                    // line that stops a hidden library reading as an
                    // unavailable one.
                    Flexible(
                      child: Text(
                        '· ${library.statusLabel} · $count',
                        style: AppType.caption.copyWith(
                          color: music.textDisabled,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return GestureDetector(
      onTap: onOpen,
      behavior: HitTestBehavior.opaque,
      // The row's semantics are [body]'s. Left in, this detector would wrap the
      // labelled node in a second tappable one with nothing to say.
      excludeFromSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xs),
          child: Row(
            children: [
              Expanded(child: body),
              const SizedBox(width: AppSpace.xxs),
              _ShowButton(library: library, onPressed: onShow),
            ],
          ),
        ),
      ),
    );
  }
}

/// The one control on a hidden row: the way back.
///
/// A word rather than an icon, because "show" is the whole affordance and an
/// eye glyph on its own would be a guess about which direction it goes. Drawn
/// in the accent, which this group otherwise has none of — that is deliberate
/// now that the row around it is tappable for something else. Two targets sit
/// side by side and only one of them is this, so the one that is has to be
/// visibly separable from the label beside it rather than reading as one more
/// piece of quiet metadata.
///
/// The full touch minimum, given to a word about four characters wide. It is
/// the smallest thing on this screen and the only way out of a state somebody
/// may have entered by accident.
class _ShowButton extends StatelessWidget {
  const _ShowButton({required this.library, required this.onPressed});

  final MusicLibrary library;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      // Named, never just "Show". A reader arriving at this node has moved on
      // from the row's own label, and "Show" on its own is a verb with no
      // object (§9).
      label: 'Show ${library.name}',
      excludeSemantics: true,
      // No haptic here. [showLibrary] answers in the hand itself, and two of
      // them for one press is a stutter rather than an acknowledgement.
      child: GestureDetector(
        onTap: onPressed,
        behavior: HitTestBehavior.opaque,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: AppSizes.minTouchTarget,
            minHeight: AppSizes.minTouchTarget,
          ),
          // Shrink-wrapped in both directions so the constraints above are what
          // decide the size. Without the factors this sits in a row of
          // unbounded height and asks for all of it.
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs),
              child: Text(
                'SHOW',
                style: AppType.utility.copyWith(color: context.music.accent),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Hides [library], says what that did *not* do, and offers the way straight
/// back.
///
/// Lives here, beside [LibraryRow], for the reason that row's own statics do:
/// three screens can hide a library and all three have to describe it in the
/// same words. A second copy of this sentence written on the sync screen is how
/// one screen ends up promising that downloads stay while another quietly does
/// not mention it.
///
/// No confirmation. [MobileController.setLibraryHidden] writes one flag and
/// re-derives the listings; nothing is deleted, nothing is disconnected, and
/// the undo below is live before the sheet has finished closing. A dialog in
/// front of that would be asking somebody to agree to something reversible.
Future<void> hideLibrary(
  BuildContext context,
  MobileController mobile,
  MusicLibrary library,
) async {
  // The phone is not a thing that can be hidden. Guarded here as well as at
  // every call site, because this is the function a fourth screen will reach
  // for and the guard should not be a thing it has to remember.
  if (library.isOnThisDevice) return;

  Haptics.toggle();
  await mobile.setLibraryHidden(library.id, true);
  if (!context.mounted) return;

  _showUndoMessage(
    context,
    '${library.name} is hidden. Its downloads and likes stay on this phone.',
    label: 'Undo',
    onPressed: () => mobile.setLibraryHidden(library.id, false),
  );
}

/// Puts [library] back into the browsing lists.
///
/// No undo offered on this side, and that is not an oversight: the thing that
/// just happened is a library reappearing, and the way to reverse it is the
/// long press that is now available on the row it reappeared in.
Future<void> showLibrary(
  BuildContext context,
  MobileController mobile,
  MusicLibrary library,
) async {
  Haptics.toggle();
  await mobile.setLibraryHidden(library.id, false);
  if (!context.mounted) return;
  showAppMessage(context, '${library.name} is back in your lists.');
}

/// The app's own transient message, with one thing to press.
///
/// `showAppMessage` is the house style and takes no action, which is exactly
/// the wrong shape for the one message in this feature that needs one: hiding
/// is offered without a confirmation *because* it is instantly reversible, and
/// a notice that says so without providing the way back is only half the
/// argument. Built on the same `ScaffoldMessenger` that function uses, so the
/// two look like the same object, and falls back to it wherever there is no
/// messenger to talk to.
///
/// Six seconds rather than four. A message somebody is expected to read and
/// then decide about needs longer than one they only read.
void _showUndoMessage(
  BuildContext context,
  String message, {
  required String label,
  required VoidCallback onPressed,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) {
    showAppMessage(context, message);
    return;
  }

  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(label: label, onPressed: onPressed),
      ),
    );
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
    required this.hiddenCount,
  });

  final MusicLibrary thisDevice;
  final int availableCount;

  /// Libraries answering right now, this phone included — the number every
  /// "across N libraries" sentence in the product counts.
  final int reachableCount;

  final bool showReach;

  /// How many libraries have been hidden.
  ///
  /// Both figures above are counted with hidden libraries left out, which is
  /// the right way to count them — a library deliberately taken out of the
  /// lists is not part of what somebody is browsing. But it means the totals
  /// visibly fall the moment one is hidden, and a number that drops without
  /// explanation is read as a number that is wrong. So the block says which of
  /// its own terms it is leaving out.
  final int hiddenCount;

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
        if (hiddenCount > 0) ...[
          const SizedBox(height: AppSpace.xs),
          // Only the reconciliation. What hiding does *not* do is said in full
          // by the group directly above this block, and saying it twice in
          // four lines would make it sound like a disclaimer.
          Text(
            '${pluralize(hiddenCount, 'library', 'libraries')} hidden, and '
            'not counted in these figures.',
            style: AppType.caption.copyWith(
              color: context.music.textDisabled,
            ),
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
    required this.loadingMore,
    required this.hasMore,
    required this.onLoadMore,
  });

  final SearchResults results;
  final _Filter filter;
  final List<_SourceGroup> groups;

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

  @override
  Widget build(BuildContext context) {
    final showArtists = _shows(_Filter.artists) && results.artists.isNotEmpty;
    final showAlbums = _shows(_Filter.albums) && results.albums.isNotEmpty;
    final showTracks = _shows(_Filter.songs) && groups.isNotEmpty;
    // Their own filter now — see [_Filter.videos] for why that changed.
    final showVideos = _shows(_Filter.videos) && results.videos.isNotEmpty;

    if (!showArtists && !showAlbums && !showTracks && !showVideos) {
      return const EmptyState(
        headline: 'NOT IN\nTHIS FILTER.',
        message: 'There are matches, but not in this category. Try "All".',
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
                count: results.videos.length,
                expressive: false,
              ),
            ),
          ),
          SliverPadding(
            padding: rowPadding,
            sliver: TrackListSliver(
              tracks: results.videos,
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
