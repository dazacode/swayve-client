/// The spine of a search that spans everything a person can reach.
///
/// One query goes out to this phone, to every paired computer whose music is
/// mirrored here, and to every plugin that says it can answer; the results
/// come back as one set with the provenance kept. This is the object that
/// makes that one act rather than several — it composes the sources, sends the
/// query, normalizes what comes back, collapses the duplicates, ranks the
/// remainder and publishes, and it publishes *more than once per query*
/// because a phone is instant and a service is a round trip.
///
/// ## What it does not do
///
/// It does not compose [MusicLibrary]s. That is the one expensive operation in
/// this area of the app — composing a library counts its songs out of the
/// whole track table — and Explore already goes to some trouble to do it once
/// per build and pass it around; see the long comment in `ExploreScreen.build`.
/// So the libraries are *handed in*, through [updateSources], and this class
/// never asks for them: not per query, not per source and certainly not per
/// result. The rejected alternative was taking a `MobileController` and
/// reading `libraries` off it, which is the tidier constructor and would have
/// walked the track table once for every source on every keystroke.
///
/// It also does not hold the results themselves for the remote sources. A
/// plugin's answers go into the track table, exactly as they always have, and
/// this reads them back out of [LibraryStore] with everything else — so a
/// streamed song is ranked beside a local one by the same code, groups under
/// its source by the same method, and carries the same row with the same
/// heart. A coordinator that stitched two result sets together would have had
/// to reproduce every one of those.
///
/// ## Publishing before everybody has answered
///
/// [UnifiedSearchResults.isSettled] is false and
/// [UnifiedSearchResults.stillAnswering] names who is out, from the moment the
/// query is sent until the last source has replied. Between those two points
/// this notifies every time anything lands. A screen that waited for the
/// slowest source before drawing the fastest would feel as slow as its slowest
/// source on every single search, and a "no matches" headline drawn while a
/// service is still answering is the interface telling somebody their search
/// failed one second before it succeeds.
library;

import 'package:flutter/foundation.dart';

import '../models/music_library.dart';
import '../models/sync_status.dart';
import '../models/track.dart';
import '../services/library_store.dart';
import 'plugin_search_gateway.dart';
import 'search_matching.dart';
import 'search_model.dart';
import 'source_attribution.dart';
import 'track_identity.dart';

/// What a library that is not a plugin can be asked for.
///
/// No videos: a video upload is a distinction a streaming service draws about
/// its own catalogue — see [Track.isVideo] — and nothing on a disk or a paired
/// computer has ever claimed to be one. Offering the filter for a source that
/// can never populate it is an interface lying about what it can do.
const _localContentTypes = <SearchContentType>{
  SearchContentType.songs,
  SearchContentType.albums,
  SearchContentType.artists,
};

/// Runs one federated search and publishes it as it arrives.
class SearchCoordinator extends ChangeNotifier {
  SearchCoordinator({
    required LibraryStore library,
    PluginSearchGateway? plugins,
    String? Function(Track track)? attributeUnstamped,
  }) : _library = library,
       _plugins = plugins,
       _unstamped = attributeUnstamped;

  final LibraryStore _library;
  final PluginSearchGateway? _plugins;

  /// Which computer a row stamped with no origin at all belongs to.
  ///
  /// One question, and the only one this class cannot answer for itself: a
  /// library synced before tracks carried an origin has rows that belong to
  /// whichever computer this phone is actually talking to, and only
  /// `MobileController` knows which that is. Handed in as a function rather
  /// than as the controller, so that the ranking code does not acquire the
  /// network stack as a dependency — see [sourceIdFor]. Null where the
  /// question cannot arise, which is every test below and every phone paired
  /// since origins existed.
  final String? Function(Track track)? _unstamped;

  List<SearchSource> _sources = const [];
  Map<String, SearchSource> _byId = const {};
  Set<String> _knownIds = const {};

  UnifiedSearchResults _results = UnifiedSearchResults.empty;
  String _query = '';
  SearchFilters _filters = SearchFilters.none;

  /// Which search is current. Bumped by [run] and by [clear], and checked by
  /// every answer before it publishes, so a slow service replying after
  /// somebody has typed something new cannot draw its results over theirs.
  /// The same guard `ExploreScreen._askedPlugins` and
  /// `PluginCatalog._searchGeneration` already use, for the same reason.
  int _generation = 0;

  /// Every place a query can be sent, this phone first.
  List<SearchSource> get sources => _sources;

  UnifiedSearchResults get results => _results;

  /// What was last searched for, untouched. Empty when nothing is.
  String get query => _query;

  SearchFilters get filters => _filters;

  /// The source holding [track], or null when this phone cannot name one.
  SearchSource? sourceFor(Track track) =>
      _byId[sourceIdFor(track, _knownIds, fallback: _unstamped)];

  // ------------------------------------------------------------- the sources

  /// Recomposes [sources] from the libraries this phone currently has.
  ///
  /// Called with the list a screen has *already* composed — `mobile.libraries`
  /// read once per build and passed everywhere, which is the arrangement
  /// Explore is built around. Deliberately cheap: a [SearchSource] is a name,
  /// a state and two small sets, so this is a handful of field reads per
  /// library and can be called from a build method.
  ///
  /// It does **not** notify, and that is the reason it is safe there. Its
  /// caller is mid-build and has by definition just been rebuilt for whatever
  /// changed; asking Provider to rebuild it again from inside its own build is
  /// the one thing that would turn this into an error.
  void updateSources(List<MusicLibrary> libraries) {
    final composed = [for (final library in libraries) _describe(library)];
    _sources = composed;
    _byId = {for (final source in composed) source.id: source};
    _knownIds = _byId.keys.toSet();
  }

  SearchSource _describe(MusicLibrary library) {
    final pluginId = library.pluginId;
    // Null for a plugin the manifest layer has nothing to say about — one that
    // is installed but not running, most often — and every field below
    // degrades to the ordinary library answer when it is. A source that shows
    // up with no declared icon and no declared content types is still a source.
    final ability = pluginId == null ? null : _plugins?.abilityFor(pluginId);
    return SearchSource(
      id: library.id,
      name: library.name,
      availability: _availabilityOf(library, ability),
      contentTypes: ability?.contentTypes ?? _localContentTypes,
      // A library whose music is mirrored on this phone can always be searched:
      // the rows are here. Only a plugin can be a source that publishes without
      // answering questions.
      canSearch: ability?.canSearch ?? true,
      isThisDevice: library.isOnThisDevice,
      pluginId: pluginId,
      iconName: ability?.iconName,
    );
  }

  /// What [library] can do about a query right now.
  ///
  /// [SourceAvailability] has four cases and they are not interchangeable: a
  /// computer that is asleep will come back on its own, a lapsed grant needs
  /// re-authorising, and a library somebody hid is doing exactly what it was
  /// told. Collapsing them into a boolean is what produces an interface that
  /// says "unavailable" and leaves somebody with nothing to do about it.
  static SourceAvailability _availabilityOf(
    MusicLibrary library,
    PluginSearchAbility? ability,
  ) {
    // Hidden first, because it outranks everything below it. Hiding is a
    // standing decision about what to browse, and a hidden library that then
    // goes to sleep should not start reading as a connection problem somebody
    // might try to fix.
    if (library.hidden) return SourceAvailability.disabled;

    // A plugin that declared a state of its own. Only consulted when it says
    // something other than "ready" — a manifest cannot talk its library out of
    // being hidden, and "ready" is the default a silent manifest produces, so
    // treating it as an assertion would let silence overrule the facts below.
    if (ability != null && ability.availability != SourceAvailability.ready) {
      return ability.availability;
    }

    if (library.isOnThisDevice) return SourceAvailability.ready;
    if (library.grant.hasExpired()) return SourceAvailability.needsAttention;
    return switch (library.link) {
      LinkState.connected => SourceAvailability.ready,
      LinkState.searching || LinkState.offline => SourceAvailability.asleep,
      LinkState.incompatible ||
      LinkState.unpaired => SourceAvailability.needsAttention,
    };
  }

  // -------------------------------------------------------------- the search

  /// Sends [text] to every source [filters] permits, and publishes as they
  /// answer.
  ///
  /// Returns when the last of them has, but nothing waits on that: the results
  /// are on [results] and a notification has been sent long before, one per
  /// source that landed.
  Future<void> run(String text, SearchFilters filters) async {
    final generation = ++_generation;
    _query = text;
    _filters = filters;

    final query = SearchQuery(text);
    if (query.isEmpty) {
      _results = UnifiedSearchResults.empty;
      notifyListeners();
      return;
    }

    // **Null is every source; the empty set is none.** Somebody who has
    // deliberately deselected everything is shown nothing, not everything —
    // see `SearchFilters.sourceIds`, which is a nullable field precisely so
    // that this distinction has somewhere to live. Getting it backwards is the
    // single likeliest bug in this design, which is why the check is one line
    // at the top rather than a condition threaded through the composition
    // below.
    final chosen = filters.sourceIds;
    if (chosen != null && chosen.isEmpty) {
      _results = const UnifiedSearchResults();
      notifyListeners();
      return;
    }

    final selected = [
      for (final source in _sources)
        if (chosen == null || chosen.contains(source.id)) source,
    ];

    final outstanding = _worthAsking(selected, filters);
    final stillAnswering = [...outstanding];
    final failures = <String, String>{};

    void publish() {
      if (generation != _generation) return;
      _results = _compose(query, filters, chosen, stillAnswering, failures);
      notifyListeners();
    }

    // The local half, immediately. Everything already in the mirror — this
    // phone's downloads, the computers' catalogues, and whatever the plugins
    // filed on an earlier search — is one pass over a list that is already in
    // memory, and there is no reason on earth to make somebody wait for a
    // network round trip to see it.
    publish();
    if (outstanding.isEmpty) return;

    final answers = _plugins!.ask(text, {
      for (final source in outstanding) source.pluginId!,
    });

    await Future.wait([
      for (final entry in answers.entries)
        entry.value.then((failure) {
          // Superseded. The results this brought back are in the library
          // either way and are worth having; what does not belong to a query
          // nobody is looking at any more is this screen's idea of who is
          // still answering.
          if (generation != _generation) return;
          stillAnswering.removeWhere((s) => s.pluginId == entry.key);
          if (failure != null) {
            // Filed against the source, not dropped. A source that failed is
            // not a source that answered with nothing, and a search that
            // quietly swallows a service being down leaves somebody believing
            // their music does not exist.
            final source = _sourceForPlugin(entry.key);
            failures[source?.id ?? entry.key] = failure;
          }
          publish();
        }),
    ]);
  }

  /// Forgets the query and everything it found.
  ///
  /// Bumps the generation as [run] does, so answers already in flight land on
  /// a search that no longer exists and are discarded rather than repopulating
  /// a screen somebody has just cleared.
  void clear() {
    _generation++;
    _query = '';
    _results = UnifiedSearchResults.empty;
    notifyListeners();
  }

  /// The sources that are worth an actual round trip.
  ///
  /// Only plugins: everything else is already mirrored on this phone and is
  /// answered by reading it. And only the plugins that can answer *this*
  /// query — [SearchSource.answers] folds together whether the source can
  /// search at all, whether it can right now, and whether it has ever heard of
  /// the kind of thing being asked for. Sending a query to one that answers
  /// false is a round trip guaranteed to return nothing, which costs somebody
  /// their battery and their patience and buys them a longer spinner.
  List<SearchSource> _worthAsking(
    List<SearchSource> selected,
    SearchFilters filters,
  ) {
    if (_plugins == null) return const [];
    // Empty means every type — see [SearchFilters.contentTypes].
    final Iterable<SearchContentType> wanted = filters.contentTypes.isEmpty
        ? SearchContentType.values
        : filters.contentTypes;
    return [
      for (final source in selected)
        if (source.isPlugin && wanted.any(source.answers)) source,
    ];
  }

  SearchSource? _sourceForPlugin(String pluginId) {
    for (final source in _sources) {
      if (source.pluginId == pluginId) return source;
    }
    return null;
  }

  // ------------------------------------------------------------ composition

  /// Everything the library currently holds that answers [query], resolved,
  /// ranked and sectioned.
  ///
  /// One pass over [LibraryStore.tracks] — the list the store already keeps
  /// derived and edits in place, so that playing a song does not invalidate
  /// it — rather than one pass per source. Bucketing by source afterwards is
  /// free; asking each source to filter the same list is the same work done
  /// once per source.
  UnifiedSearchResults _compose(
    SearchQuery query,
    SearchFilters filters,
    Set<String>? chosen,
    List<SearchSource> stillAnswering,
    Map<String, String> failures,
  ) {
    final scored = <({Track track, double score})>[];
    for (final track in _library.tracks) {
      final sourceId = sourceIdFor(track, _knownIds, fallback: _unstamped);
      // A row whose library this phone can no longer name is kept when nothing
      // was narrowed and dropped when something was. It is genuinely in the
      // library — it can be liked, and it is listed — so hiding it from an
      // unfiltered search would be losing somebody's music; but it belongs to
      // no source, so it cannot honestly be part of a result narrowed *to*
      // particular sources.
      if (chosen != null && !chosen.contains(sourceId)) continue;

      final source = _byId[sourceId];
      if (!_passes(track, source, filters)) continue;

      final score = relevanceOf(track, query);
      if (score <= 0) continue;
      scored.add((track: track, score: score));
    }

    final resolved = collapseDuplicates(scored, sourceFor)
      ..sort(_ordering(filters.sort));

    final wanted = filters.contentTypes;
    bool wants(SearchContentType type) =>
        wanted.isEmpty || wanted.contains(type);

    final songs = wants(SearchContentType.songs)
        ? [
            for (final r in resolved)
              if (!r.best.isVideo) r,
          ]
        : const <ResolvedTrack>[];
    final videos = wants(SearchContentType.videos)
        ? [
            for (final r in resolved)
              if (r.best.isVideo) r,
          ]
        : const <ResolvedTrack>[];

    return UnifiedSearchResults(
      // Over the songs, or over the uploads when there are no songs. A Top
      // Result is a thing to press play on, and which of the two lists it came
      // out of is not something anybody is deciding between.
      topResult: standoutOf(songs.isNotEmpty ? songs : videos),
      songs: songs,
      videos: videos,
      albums: wants(SearchContentType.albums)
          ? _collectBy(
              // A track naming no release at all is not a record with the
              // empty string as its title — it is a single, or a video, with
              // nothing to open. `Track.albumKey` still has to return
              // something for it (grouping cannot fail; see its own
              // comment), but that something is a key of its own rather than
              // a real release, and listing it here would offer a tap that
              // leads to a page holding the one song already sitting in the
              // Songs section above it.
              [
                for (final r in resolved)
                  if (r.best.album.trim().isNotEmpty || r.best.albumId != null)
                    r,
              ],
              (t) => t.albumKey,
            )
          : const [],
      artists: wants(SearchContentType.artists)
          ? _collectBy(resolved, (t) => t.artistKey)
          : const [],
      bySource: _sections([...songs, ...videos]),
      isSettled: stillAnswering.isEmpty,
      stillAnswering: List.unmodifiable(stillAnswering),
      failures: Map.unmodifiable(failures),
    );
  }

  /// Whether [track] survives everything in [filters] that is not the words.
  bool _passes(Track track, SearchSource? source, SearchFilters filters) {
    if (filters.downloadedOnly && !track.isPlayableOffline) return false;
    if (!filters.includeExplicit && track.explicit) return false;

    // [SearchFilters.language] is deliberately not applied. Nothing on a
    // [Track] records what language a recording is in — the alternate-names
    // layer records what scripts its *titles* are written in, which is a
    // different question — and filtering on a field that does not exist would
    // silently return nothing for every value. It stays on the filter object
    // because the type is the contract for a feature that is coming; it is not
    // pretended to work here.

    return switch (filters.availability) {
      AvailabilityFilter.any => true,
      // On this phone, or on something awake. Anything needing a machine woken
      // up is excluded, which is the whole of what "playable now" promises.
      AvailabilityFilter.playableNow =>
        track.isPlayableOffline || (source?.availability.canAnswer ?? false),
      // Deliberately the other way round: everything this phone is *not*
      // holding, which is how somebody goes looking for what they have not
      // downloaded yet.
      AvailabilityFilter.remote => !track.isPlayableOffline,
    };
  }

  /// The comparator for one [SearchSort].
  ///
  /// Every one of them falls back to relevance, and then to the title, on a
  /// tie. `sort` is not stable in Dart, so two songs of the same length under
  /// "Duration" would otherwise swap places every time the list was rebuilt —
  /// which on a screen that re-ranks per keystroke is a list that visibly
  /// shuffles under somebody's thumb.
  int Function(ResolvedTrack, ResolvedTrack) _ordering(SearchSort sort) {
    int byScore(ResolvedTrack a, ResolvedTrack b) {
      final byRank = b.score.compareTo(a.score);
      return byRank != 0
          ? byRank
          : a.best.title.toLowerCase().compareTo(b.best.title.toLowerCase());
    }

    return switch (sort) {
      SearchSort.relevance => byScore,
      SearchSort.title => (a, b) {
        final by = a.best.title.toLowerCase().compareTo(
          b.best.title.toLowerCase(),
        );
        return by != 0 ? by : byScore(a, b);
      },
      SearchSort.artist => (a, b) {
        final by = a.best.artist.toLowerCase().compareTo(
          b.best.artist.toLowerCase(),
        );
        return by != 0 ? by : byScore(a, b);
      },
      SearchSort.album => (a, b) {
        final by = a.best.album.toLowerCase().compareTo(
          b.best.album.toLowerCase(),
        );
        return by != 0 ? by : byScore(a, b);
      },
      SearchSort.duration => (a, b) {
        final by = a.best.duration.compareTo(b.best.duration);
        return by != 0 ? by : byScore(a, b);
      },
    };
  }

  /// The matching songs gathered under a key they share — a release, or a
  /// credit.
  ///
  /// ## Why an album result is a [ResolvedTrack]
  ///
  /// Because [UnifiedSearchResults] says so: its `albums` and `artists` are
  /// lists of the same type as its songs, and there is no album or artist type
  /// in `search_model.dart` at all. Read literally that is what it asks for,
  /// and it is not as strange as it first looks — Swayve derives albums and
  /// artists from the tracks it holds everywhere else too, so a release *is* a
  /// run of songs here, and the best-matching one of them stands for it with
  /// the rest as its [ResolvedTrack.alternates] and every holder in
  /// [ResolvedTrack.sources].
  ///
  /// The rejected alternative was inventing `ResolvedAlbum` and
  /// `ResolvedArtist` in this file. They would be better types and they would
  /// not be the contract — and a second, parallel vocabulary for results is
  /// exactly the drift the model file was written to prevent.
  List<ResolvedTrack> _collectBy(
    List<ResolvedTrack> ranked,
    String Function(Track track) keyOf,
  ) {
    final groups = <String, List<ResolvedTrack>>{};
    // The keys in the order they were first seen, which — because [ranked] is
    // already sorted — is the order of each group's best member. Relying on a
    // map's iteration order for that would work today and be an accident.
    final order = <String>[];
    for (final result in ranked) {
      final key = keyOf(result.best);
      final members = groups.putIfAbsent(key, () {
        order.add(key);
        return <ResolvedTrack>[];
      });
      members.add(result);
    }

    final collected = <ResolvedTrack>[];
    for (final key in order) {
      final members = groups[key]!;
      final sources = <SearchSource>[];
      final seen = <String>{};
      for (final member in members) {
        for (final source in member.sources) {
          if (seen.add(source.id)) sources.add(source);
        }
      }
      collected.add(
        ResolvedTrack(
          best: members.first.best,
          alternates: [for (final member in members.skip(1)) member.best],
          sources: sources,
          score: members.first.score,
        ),
      );
    }
    return collected;
  }

  /// The same results, grouped under the source that is holding the copy each
  /// one would play, in [sources]' own order — this phone first.
  List<SourceSection> _sections(List<ResolvedTrack> ranked) {
    final buckets = <String, List<ResolvedTrack>>{};
    for (final result in ranked) {
      final source = result.sources.isEmpty ? null : result.sources.first;
      if (source == null) continue;
      buckets.putIfAbsent(source.id, () => []).add(result);
    }
    return [
      for (final source in _sources)
        if (buckets[source.id] case final results?)
          SourceSection(source: source, results: results),
    ];
  }
}
