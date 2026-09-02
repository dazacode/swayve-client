/// The reader for everything a running plugin registered.
///
/// `PluginHostContext` has held nine lists of providers since plugins arrived
/// and nothing has ever read them. This is what reads them — the single place
/// the app asks a plugin anything, so that no screen, store or controller ever
/// touches `SwayveSearchProvider` or learns that a particular plugin exists.
///
/// ## What it does with an answer
///
/// A plugin's tracks are written into the ordinary track table, stamped with
/// `origin_device_id = 'plugin:<id>'`. That one decision is why the rest of
/// this feature is small: from that point on a plugin's music is a library
/// like a paired computer's, and every list, heart, row, grouping and download
/// affordance in the app already knows what to do with one.
///
/// ## Error isolation
///
/// Principle 7 — a broken plugin must never break Swayve — is enforced here
/// rather than trusted. Every call is deadline-bounded by the host regardless
/// of what the plugin does with the cancellation token, a plugin that throws is
/// recorded and skipped rather than sinking the whole search, and the result
/// says out loud when it is incomplete instead of letting an empty list read as
/// "there is nothing".
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../database/app_database.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../lyrics/lyrics_quality.dart';
import '../models/installed_plugin.dart';
import '../models/collections.dart';
import '../models/music_library.dart';
import '../models/track.dart';
import '../search/plugin_search_gateway.dart';
import '../search/search_model.dart';
import '../services/app_paths.dart';
import '../services/canonical_artwork_resolver.dart';
import '../services/library_store.dart';
import 'plugin_host_context.dart';
import 'plugin_manager.dart';
import 'plugin_track_mapper.dart';

/// What one plugin was unable to do, in words worth showing somebody.
class PluginFailure {
  const PluginFailure({
    required this.pluginName,
    required this.message,
    this.pluginId = '',
  });

  /// Which plugin, as the app identifies one.
  ///
  /// Added alongside [pluginName] rather than instead of it, because the two
  /// are for different readers: the name goes on screen, and the id is what
  /// files this failure against a source in
  /// `UnifiedSearchResults.failures`. Defaulted rather than required so that
  /// nothing already constructing one had to change.
  final String pluginId;

  final String pluginName;

  /// Already a plain sentence, written by the host rather than by the plugin.
  ///
  /// The SDK's own `message` field never reaches here: it is developer prose
  /// by contract, and this string goes on screen. See
  /// `PluginCatalog._describe` for how a failure's stable `code` becomes copy
  /// and where the developer's version of the same failure is written down.
  final String message;
}

/// Everything the plugins said about one query.
///
/// The tracks themselves are not in here — they have gone into the library,
/// which is where the screens read them from. What is left is the part a
/// result list cannot tell you by looking at it: whether anybody is still
/// answering, and whether what arrived is all there was.
class PluginSearchOutcome {
  const PluginSearchOutcome({
    required this.trackIds,
    required this.failures,
    required this.partial,
  });

  static const empty = PluginSearchOutcome(
    trackIds: <String>[],
    failures: <PluginFailure>[],
    partial: false,
  );

  /// The ids of the matching tracks, best first, in the order the plugins
  /// ranked them.
  ///
  /// Ids rather than tracks, because the rows are now in [LibraryStore] and a
  /// second copy of them held here would go stale the moment one was liked or
  /// downloaded.
  final List<String> trackIds;

  /// The plugins that could not answer. Empty is the ordinary case.
  final List<PluginFailure> failures;

  /// Whether any plugin said its own results were incomplete, or failed
  /// outright.
  ///
  /// The distinction this preserves is the one the SDK insists on: a provider
  /// returning nothing and a provider being unable to look are different
  /// facts, and "NO MATCHES" is only honest about the first.
  final bool partial;

  bool get isEmpty => trackIds.isEmpty;
}

/// Reads the installed plugins and turns what they know into library rows.
class PluginCatalog extends ChangeNotifier {
  PluginCatalog({
    required PluginManager plugins,
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    http.Client? httpClient,
    CanonicalArtworkResolver? canonicalArtwork,
  }) : _plugins = plugins,
       _db = database,
       _library = library,
       _paths = paths,
       _http = httpClient ?? http.Client(),
       _canonicalArtwork = canonicalArtwork {
    // Rows belonging to a plugin that is no longer running are rows nothing
    // can play, so they go when it does. Claimed here rather than called from
    // the settings screen: switching a plugin off has to have the same
    // consequence however it was switched off.
    _plugins.onDeactivated = _forget;

    // A plugin being installed, enabled or disabled changes which libraries
    // exist, and the manager is the only object that knows it happened. Without
    // this, switching YouTube Music on published nothing: the manager notified
    // its own listeners — the settings screen, which is why that page always
    // looked right — and everything reading libraries through this object was
    // never told, so the new library did not appear until something unrelated
    // forced a rebuild.
    //
    // [_forget] covers a disabled plugin's *rows*, and is not a substitute for
    // this: it returns early when the plugin had nothing filed, and it is never
    // called at all when one is switched on.
    _plugins.addListener(_librariesChanged);

    // Whatever plugins happen to be active already — after `restore()` ran
    // before this object was built, in a test that hands over a manager with
    // plugins already started — needs the same auth watch a newly-activated
    // one gets from [_librariesChanged]. See [_reconcileAuthWatches].
    _reconcileAuthWatches();
  }

  final PluginManager _plugins;
  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;
  final http.Client _http;
  final CanonicalArtworkResolver? _canonicalArtwork;

  /// How many results to ask each plugin for.
  ///
  /// Twenty is the SDK's own default and is about the number a phone screen
  /// can show before somebody stops reading. It is a ceiling per kind rather
  /// than a total — see `SwayveSearchQuery.limit`.
  static const _searchLimit = 20;

  /// How many songs to take from a plugin's own catalogue at a time.
  ///
  /// Fifty is the SDK's default page size for a browse, and a browse is a
  /// different act from a search: nobody typed anything, so the page is a
  /// shelf to scroll rather than a ranked answer to read. More arrives when
  /// somebody asks for it — see [browseMore].
  static const _browseLimit = 50;

  /// Canonical artwork is enrichment. Keep it from competing with the first
  /// paint of a large result page or with the artwork for the current track.
  static const _canonicalEnhancementsAtATime = 2;
  static const _artworkDownloadsAtATime = 4;
  static const _artistLookupsAtATime = 2;

  final Map<String, Future<String?>> _pluginArtworkInFlight = {};
  final Map<String, ({SwayveTrack track, String pluginId})>
  _pluginArtworkByTrack = {};
  final Map<String, String> _pluginArtistArtwork = {};
  final Map<String, String> _displayArtworkByTrack = {};
  int _activeArtworkDownloads = 0;
  final List<_ArtworkDownloadJob> _artworkDownloadQueue = [];
  int _activeArtistLookups = 0;
  final List<Future<void> Function()> _artistLookupQueue = [];
  final Map<String, Future<void>> _artistLookupInFlight = {};
  final Set<String> _idleArtworkBackfillScheduled = {};
  bool _artworkPaused = false;
  final Map<String, Future<void>> _canonicalEnhancementInFlight = {};
  int _activeCanonicalEnhancements = 0;
  final List<Future<void> Function()> _canonicalEnhancementQueue = [];

  /// The last playable source resolved for a media id, and when it goes stale.
  ///
  /// Kept so that starting a queue of ten plugin tracks does not resolve the
  /// same song twice — the player asks once to decide the queue and again if a
  /// source expires mid-play. Bounded by nothing, because it holds a URL and a
  /// timestamp per song actually played in one session.
  final Map<String, _CachedSource> _sources = {};

  /// Which search is current, so a slow plugin answering after the query moved
  /// on cannot publish its results over a newer one.
  int _searchGeneration = 0;

  bool _searching = false;

  /// Whether a plugin search is in flight. What Explore draws its quiet
  /// "still looking" line from.
  bool get isSearching => _searching;

  // ---------------------------------------------------------- authentication

  /// The subscription watching each active plugin's [SwayveAuthProvider], by
  /// plugin id. Present only for a plugin that registered one; absent for
  /// every other active plugin, and removed the moment a plugin stops being
  /// active — see [_reconcileAuthWatches].
  final Map<String, StreamSubscription<SwayveAuthState>> _authWatches = {};

  /// The last state each watched plugin reported, by plugin id.
  ///
  /// This is the thing the settings screen actually wants: it draws
  /// "Connected as X" or a sign-in prompt off it directly, rather than
  /// keeping a second subscription to a stream this object is already
  /// listening to. Absent for a plugin that has not reported anything yet —
  /// which includes every plugin that declares no [SwayveAuthProvider] at
  /// all, since nothing here ever populates an entry for one of those.
  final Map<String, SwayveAuthState> _authStates = {};

  /// [pluginId]'s last-known sign-in state, or null when it has not reported
  /// one — either because it declares no `authentication` capability, or
  /// because it has not answered yet.
  SwayveAuthState? authStateFor(String pluginId) => _authStates[pluginId];

  /// Subscribes to every active plugin's auth provider that is not already
  /// watched, and drops the watch for any plugin that stopped being active.
  ///
  /// Idempotent and cheap to call on every libraries change — see
  /// [_librariesChanged] — because it only ever acts on the difference
  /// between "watched" and "active", both of which are small sets.
  void _reconcileAuthWatches() {
    final activeIds = {for (final entry in _plugins.active) entry.plugin.id};

    for (final id in _authWatches.keys.toList()) {
      if (activeIds.contains(id)) continue;
      _authWatches.remove(id)?.cancel();
      _authStates.remove(id);
      // A plugin that stopped running is not one whose liked-songs shelf
      // should still look "already synced" the moment it starts again — the
      // library it was filling might belong to a different account by then.
      _likedSync.remove(id);
    }

    for (final entry in _plugins.active) {
      final id = entry.plugin.id;
      if (_authWatches.containsKey(id)) continue;
      final providers = entry.context.registeredAuthProviders;
      if (providers.isEmpty) continue;
      _watchAuth(id, providers.first);
    }
  }

  /// Starts watching [pluginId]'s [provider], and asks it directly for its
  /// current state once.
  ///
  /// The SDK asks a provider's `authStateChanges` to replay the current state
  /// to a new listener, which would make the direct [SwayveAuthProvider.authState]
  /// call below redundant for a provider that honours it. It is not trusted
  /// to be redundant: "should" is not "must" in the SDK's own words, a
  /// listener that never fires leaves [authStateFor] permanently null for a
  /// plugin that is in fact signed in, and `authState()` is documented safe
  /// to call at any time without prompting the user — so this asks both ways
  /// and lets whichever answers first win.
  void _watchAuth(String pluginId, SwayveAuthProvider provider) {
    _authWatches[pluginId] = provider.authStateChanges.listen(
      (state) => _handleAuthState(pluginId, state),
      onError: (Object error) {
        // A broken auth stream is the plugin's problem, not a reason to take
        // down the catalogue's own bookkeeping for every other plugin.
        Log.warn(
          LogSubsystem.plugin,
          'Plugin auth stream failed',
          data: {'plugin': pluginId},
          error: error,
        );
      },
    );
    unawaited(_primeAuthState(pluginId, provider));
  }

  Future<void> _primeAuthState(
    String pluginId,
    SwayveAuthProvider provider,
  ) async {
    try {
      _handleAuthState(pluginId, await provider.authState());
    } catch (_) {
      // The stream subscription in [_watchAuth] is the primary path; this is
      // a courtesy for a plugin whose stream does not replay its current
      // state, and a plugin that cannot answer either way is simply one
      // [authStateFor] has nothing to say about yet.
    }
  }

  /// Records [state] as [pluginId]'s current answer and, on every `signedIn`
  /// emission, asks it to fill its liked-songs shelf.
  ///
  /// Every emission is handled the same way, not only the first "just signed
  /// in" one: [syncLikedSongs] already guards itself against re-fetching a
  /// session it has already synced (`_LikedSync.asked`), so calling it again
  /// on a repeat `signedIn` emission costs one cheap early return rather than
  /// a second network round trip. That is what lets [_primeAuthState] and the
  /// stream both call this without either one needing to know whether the
  /// other already has.
  ///
  /// The [syncLikedSongs] call is unconditional on `state.isSignedIn` —
  /// deliberately not folded into the `state == _authStates[pluginId]`
  /// dedup below. `SwayveAuthState` compares by value, and a plugin with no
  /// account name to report (`accountLabel` stays null) answers every
  /// `signedIn` with a value equal to any other — including the *optimistic*
  /// one [_primeAuthState] already recorded from a cookie that later turns
  /// out to be bad. A dedup on equality would then see the real sign-in that
  /// follows as "nothing changed" and never ask for the liked-songs shelf at
  /// all, which is exactly the failure this used to have: connect
  /// successfully, and nothing shows up. `notifyListeners()` is still worth
  /// skipping on a genuine repeat, since nothing a watcher reads changed —
  /// that dedup just cannot be allowed to gate the sync attempt too.
  ///
  /// A state that moves to `expired` or `failed` is not specially handled
  /// here beyond being recorded — that is deliberate. Recording it is what
  /// makes it visible through [authStateFor], which is the whole point: a
  /// sync that failed because the session went bad already left its own
  /// [PluginFailure] in [likedSongsSyncFailure], and the settings screen
  /// reads both to tell "your cookie needs replacing" apart from "the network
  /// hiccupped".
  void _handleAuthState(String pluginId, SwayveAuthState state) {
    final changed = _authStates[pluginId] != state;
    _authStates[pluginId] = state;
    if (changed) notifyListeners();
    if (state.isSignedIn) unawaited(syncLikedSongs(pluginId));
  }

  // ------------------------------------------------------------- libraries

  /// Every enabled plugin, described as a library.
  ///
  /// Composed on demand rather than held, exactly as
  /// `MobileController.libraries` is and for the same reason: the count comes
  /// out of the track table and the grant off the manifest, and neither is
  /// this object's to cache.
  List<MusicLibrary> get libraries => [
    for (final entry in _plugins.active)
      MusicLibrary.forPlugin(
        pluginId: entry.plugin.id,
        name: entry.plugin.name,
        trackCount: _db.trackCountForOrigin(
          Track.originForPlugin(entry.plugin.id),
        ),
        grant: entry.plugin.grant,
        addedAt: entry.plugin.installedAt,
      ),
  ];

  /// Bumped whenever the answer [libraries] would give has changed.
  ///
  /// Counted rather than measured, and that is the point. The obvious way to
  /// describe these libraries is to state them — which plugins are running and
  /// how many songs each is holding — and the count half of that is a
  /// `SELECT COUNT(*)` per plugin, on the platform thread, every time anybody
  /// asks. What asks is a `select`, and a `select` runs its selector on *every*
  /// notification: a plugin filling artwork six covers at a time was therefore
  /// putting a pair of queries through the database per batch, to produce a
  /// number that had not changed since the last batch.
  ///
  /// A revision is the same information for no work. Nothing outside this class
  /// can change what [libraries] returns — the rows come from [_file] and go
  /// from [_forget], and the set of plugins comes from the manager — so
  /// bumping it at those three points is exhaustive by construction.
  int _librariesRevision = 0;

  /// A cheap description of the libraries this publishes, for a screen that
  /// needs to know when they change.
  ///
  /// [libraries] itself cannot be watched: it composes a fresh list on every
  /// call, so it compares unequal to its own previous answer and a selector
  /// returning it would rebuild on every notification anything makes. This is
  /// a string that changes exactly when one of those libraries does, so a
  /// selector can compare it and rebuild only when one of them actually moved.
  ///
  /// The ids are in it as well as the revision because they are free — the
  /// manager holds them in memory — and because they make the value legible in
  /// a debugger, where a bare integer says nothing about what it describes.
  String get librariesSignature =>
      '$_librariesRevision:'
      '${[for (final entry in _plugins.active) entry.plugin.id].join(',')}';

  /// Records that the libraries changed, and says so.
  void _librariesChanged() {
    _librariesRevision++;
    // A plugin activating or deactivating is exactly the moment its set of
    // auth watches has to be recomputed — see [_reconcileAuthWatches]. Every
    // other reason this fires (a rename, a permission change) makes the
    // reconciliation a no-op, which is cheaper than a second listener
    // dedicated to telling the two apart.
    _reconcileAuthWatches();
    notifyListeners();
  }

  /// The plugin behind [track], when it is running.
  ///
  /// Null both for a song that came from a disk or a computer and for one
  /// whose plugin has been switched off — and the caller wants those treated
  /// the same way, because neither can be resolved.
  InstalledPlugin? pluginFor(Track track) {
    final id = track.pluginId;
    if (id == null) return null;
    for (final entry in _plugins.active) {
      if (entry.plugin.id == id) return entry.plugin;
    }
    return null;
  }

  /// Whether [track] belongs to a plugin that is running right now.
  bool canServe(Track track) => pluginFor(track) != null;

  // ------------------------------------------------------- declared abilities

  /// Every running plugin, described as something a search can be sent to.
  ///
  /// Composed on demand for the reason [libraries] is, and cheaply: unlike a
  /// [MusicLibrary] there is no count in here, so this is a handful of map
  /// reads per plugin and can be asked for freely.
  List<PluginSearchAbility> get searchAbilities => [
    for (final entry in _plugins.active) _abilityOf(entry),
  ];

  /// What [pluginId] declared, or null when no such plugin is running.
  PluginSearchAbility? searchAbilityFor(String pluginId) {
    final entry = _entryFor(pluginId);
    return entry == null ? null : _abilityOf(entry);
  }

  PluginSearchAbility _abilityOf(
    ({InstalledPlugin plugin, PluginHostContext context}) entry,
  ) {
    final manifest = entry.plugin.manifestJson;
    return PluginSearchAbility(
      pluginId: entry.plugin.id,
      name: entry.plugin.name,
      // The runtime fact, not the declared one. A manifest can claim anything;
      // whether a search provider was actually registered is the only answer
      // that predicts what asking would do.
      canSearch: entry.context.registeredSearchProviders.isNotEmpty,
      contentTypes: _declaredContentTypes(manifest),
      availability: _declaredAvailability(manifest),
      iconName: _declaredIcon(manifest),
    );
  }

  /// The icon a manifest names, under either of the two spellings a plugin
  /// might reasonably have used. Null when it names none — see
  /// `SearchSource.iconName` for why one is not invented.
  static String? _declaredIcon(Map<String, Object?> manifest) {
    for (final key in const ['iconName', 'icon']) {
      final value = manifest[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  static Set<SearchContentType> _declaredContentTypes(
    Map<String, Object?> manifest,
  ) {
    final search = manifest['search'];
    // Under `search.contentTypes` where a manifest groups its search keys, and
    // at the top level where it does not. Both spellings are in the wild and
    // neither is worth making an author guess.
    final declared = search is Map
        ? (search['contentTypes'] ?? manifest['contentTypes'])
        : manifest['contentTypes'];
    if (declared is! List) return defaultPluginContentTypes;

    final types = <SearchContentType>{};
    for (final entry in declared) {
      if (entry is! String) continue;
      final wire = entry.trim().toLowerCase();
      for (final type in SearchContentType.values) {
        // The enum's own name, and `tracks` beside `songs` because the SDK
        // calls them tracks and a manifest author is at least as likely to
        // reach for the SDK's word as for this app's.
        if (type.name == wire ||
            (type == SearchContentType.songs && wire == 'tracks')) {
          types.add(type);
        }
      }
    }
    // A declaration that parsed to nothing is treated as no declaration at
    // all. Reading it as "this plugin answers nothing" would silently drop a
    // working source over a typo in a manifest.
    return types.isEmpty ? defaultPluginContentTypes : types;
  }

  static SourceAvailability _declaredAvailability(
    Map<String, Object?> manifest,
  ) {
    final declared = manifest['availability'];
    if (declared is! String) return SourceAvailability.ready;
    for (final value in SourceAvailability.values) {
      if (value.name == declared.trim()) return value;
    }
    return SourceAvailability.ready;
  }

  // ---------------------------------------------------------------- search

  /// Asks the enabled plugins about [text] and files what comes back.
  ///
  /// [within] names which of them to ask, by plugin id. **Null asks every
  /// one**, which is what every caller predating source filtering means and
  /// therefore what null has to keep meaning; an empty set asks nobody and
  /// returns [PluginSearchOutcome.empty] without a round trip. The distinction
  /// is the same one `SearchFilters.sourceIds` draws and it is drawn the same
  /// way here so that a coordinator can pass one straight through to the
  /// other.
  ///
  /// Returns [PluginSearchOutcome.empty] immediately when no plugin is running
  /// or the query is blank, without touching the database or notifying —
  /// Explore calls this on every settled keystroke and the overwhelmingly
  /// common case is an app with no plugins at all.
  Future<PluginSearchOutcome> search(String text, {Set<String>? within}) {
    final query = text.trim();
    // A new question, so nothing about the last one's position survives it.
    _searchedFor = query;
    _searchedWithin = within;
    _searchCursors.clear();
    return _searchPage(query, more: false);
  }

  /// The query the cursors below belong to. Empty when nothing is being
  /// searched.
  String _searchedFor = '';

  /// Which plugins the current search was sent to, and null when it went to
  /// all of them. Held so that [searchMore] carries on asking the same set —
  /// a second page that quietly widened to every plugin would return results
  /// from sources the reader had deselected.
  Set<String>? _searchedWithin;

  /// How far through its answer each plugin has read, by plugin id, with one
  /// entry per search provider it registered and null where that provider has
  /// run out.
  ///
  /// Per provider rather than one per plugin for the same reason the browse
  /// cursors are: a continuation token belongs to the provider that issued it,
  /// and handing one provider's bookmark to another is the one way to get an
  /// answer that is wrong rather than absent.
  final Map<String, List<String?>> _searchCursors = {};

  bool _searchingMore = false;

  /// Whether a further page is being fetched right now.
  ///
  /// Separate from [isSearching] because the two mean different things on
  /// screen: one is "there are no results yet", the other is "there are
  /// results and more are coming", and drawing the first over a list somebody
  /// is reading would take it away from them.
  bool get isSearchingMore => _searchingMore;

  /// Whether any plugin has more of this answer to give.
  bool get hasMoreResults => _searchCursors.values.any(
    (cursors) => cursors.any((cursor) => cursor != null),
  );

  /// Takes the next page of the search already run.
  ///
  /// ## Why the results are paged rather than capped
  ///
  /// They used to be capped, at twenty per plugin, and the number was defended
  /// as "about what a phone screen can show before somebody stops reading".
  /// That is a fair description of a *first* page and a bad one of a limit,
  /// because it assumes the reader has found what they came for by then. The
  /// search that most needs this app is the one that goes looking for something
  /// the catalogue does not have — a beat, a remix, a demo — and that search is
  /// precisely the one where the wanted result is not in the first twenty. A
  /// ceiling there is not a kindness, it is the app deciding the answer is over.
  ///
  /// So there is no ceiling. The plugin already paged its own answer — it packs
  /// a cursor per shelf into the one opaque string the SDK has a slot for, and
  /// refuses to restart a shelf that has ended — and none of that was ever
  /// asked for. This asks.
  ///
  /// A no-op when there is nothing more to have, when nothing has been searched
  /// yet, or when a page is already in flight, so a scroll position that keeps
  /// firing while the network answers costs one request rather than ten.
  Future<PluginSearchOutcome> searchMore() {
    if (_searchedFor.isEmpty ||
        _searching ||
        _searchingMore ||
        !hasMoreResults) {
      return Future.value(PluginSearchOutcome.empty);
    }
    return _searchPage(_searchedFor, more: true);
  }

  Future<PluginSearchOutcome> _searchPage(
    String query, {
    required bool more,
  }) async {
    final within = _searchedWithin;
    final sources = _plugins.active
        .where((e) => e.context.registeredSearchProviders.isNotEmpty)
        // Null means every plugin; a set means exactly those. See [search].
        .where((e) => within == null || within.contains(e.plugin.id))
        .toList();
    if (query.isEmpty || sources.isEmpty) return PluginSearchOutcome.empty;

    // A further page belongs to the search that is already running, so it must
    // not claim a generation of its own — doing so would make the page that
    // asked for it look stale to itself. It still checks the generation
    // afterwards, which is what makes a page that lands after somebody has
    // typed something new get dropped.
    final generation = more ? _searchGeneration : ++_searchGeneration;
    if (more) {
      _searchingMore = true;
    } else {
      _searching = true;
    }
    notifyListeners();

    final answers = await Future.wait([
      for (final entry in sources)
        _searchOne(entry, query, more ? _searchCursors[entry.plugin.id] : null),
    ]);
    if (generation != _searchGeneration) {
      if (more) _searchingMore = false;
      return PluginSearchOutcome.empty;
    }

    final failures = <PluginFailure>[];
    final found = <({SwayveTrack track, String pluginId})>[];
    var partial = false;
    for (final answer in answers) {
      if (answer.failure != null) {
        failures.add(answer.failure!);
        partial = true;
        continue;
      }
      partial = partial || answer.partial;
      // Recorded only on success, so a page that failed leaves the bookmark
      // where it was and the retry asks for the same page rather than skipping
      // it.
      _searchCursors[answer.pluginId] = answer.cursors;
      for (final track in answer.tracks) {
        found.add((track: track, pluginId: answer.pluginId));
      }
    }

    final ids = _file(found);
    _searching = false;
    _searchingMore = false;
    notifyListeners();

    // Artwork is fetched after the rows are visible rather than before, so a
    // result list appears at the speed of the search rather than at the speed
    // of twenty images. The covers fill in behind it.
    unawaited(_fillArtwork(found));

    return PluginSearchOutcome(
      trackIds: ids,
      failures: failures,
      partial: partial,
    );
  }

  /// One plugin's answer, with every way it can go wrong already handled.
  ///
  /// [resume] is where each of this plugin's providers had got to, or null for
  /// a first page. A provider whose entry is null has already reached the end
  /// of its answer and is not asked again — asking would restart it from the
  /// top and hand back the first twenty results a second time, as though they
  /// were new.
  Future<_PluginAnswer> _searchOne(
    ({InstalledPlugin plugin, PluginHostContext context}) entry,
    String text,
    List<String?>? resume,
  ) async {
    final providers = entry.context.registeredSearchProviders;
    final cancel = _Deadline();
    try {
      final results = await Future.wait([
        for (var i = 0; i < providers.length; i++)
          if (resume != null && (i >= resume.length || resume[i] == null))
            Future.value(SwayveSearchResult.empty)
          else
            providers[i].search(
              SwayveSearchQuery(
                text: text,
                // Tracks only. The SDK asks a provider to honour `kinds` and
                // says plainly that returning what was not asked for wastes the
                // user's bandwidth — and albums and artists are not wanted
                // here, because this app derives both from the songs it holds.
                // A plugin album becomes an album the moment its tracks are in
                // the table.
                kinds: const {SwayveSearchKind.track},
                limit: _searchLimit,
                cursor: resume?[i],
              ),
              cancel: cancel,
            ),
      ]).timeout(SwayveTimeouts.operation);

      return _PluginAnswer(
        pluginId: entry.plugin.id,
        tracks: [for (final result in results) ...result.tracks],
        cursors: [for (final result in results) result.cursor],
        partial: results.any((r) => r.partial),
      );
    } catch (error) {
      // The host's own deadline, applied regardless of what the plugin did
      // with the token it was handed. Cancelling afterwards is what stops a
      // provider that ignored the timeout from carrying on in the background
      // for as long as its own network stack allows.
      cancel.cancel();
      return _PluginAnswer.failed(
        pluginId: entry.plugin.id,
        failure: PluginFailure(
          pluginId: entry.plugin.id,
          pluginName: entry.plugin.name,
          message: _describe(
            error,
            entry.plugin.name,
            pluginId: entry.plugin.id,
            operation: 'search',
          ),
        ),
      );
    }
  }

  /// Writes what the plugins found into the library, and returns the ids in
  /// the order they were ranked.
  ///
  /// One upsert and one reload for the whole batch. Both are passes over the
  /// track table, and doing them per result would make a twenty-song answer
  /// twenty rebuilds of every list in the app.
  ///
  /// [reloadLibrary] skips the reload — the DB write still lands, only the
  /// re-read-and-regroup of the whole table is deferred. [_syncLikedToCompletion]
  /// is the caller that needs this: paging through a library of thousands of
  /// songs would otherwise re-read and re-group the *entire* growing table on
  /// every fifty-song page, which turns a sign-in into an O(n²) walk of the
  /// table on the UI isolate — exactly the kind of thing that freezes the
  /// whole app (and the desktop it's running on) partway through a big
  /// library. The caller is responsible for reloading once it is done paging.
  List<String> _file(
    List<({SwayveTrack track, String pluginId})> found, {
    String? albumArtist,
    bool reloadLibrary = true,
  }) {
    if (found.isEmpty) return const [];

    final seenAt = DateTime.now();
    final rows = <Track>[];
    final ids = <String>[];
    final already = <String>{};
    // Everything this device already knows about this batch, in one statement.
    // Each row has to be merged with its existing copy — the downloaded file,
    // its size, the cached cover, the play count — and asking per row turned a
    // fifty-song page into fifty joins.
    final existing = _db.tracksByIds([
      for (final entry in found) entry.track.id.uri,
    ]);
    for (final entry in found) {
      final id = entry.track.id.uri;
      // A plugin that returned the same item twice, or two plugins that mint
      // the same id — which they cannot, since the id carries the plugin's own
      // name, but the upsert would be a wasted write either way.
      if (!already.add(id)) continue;
      ids.add(id);
      rows.add(
        pluginTrackToTrack(
          entry.track,
          pluginId: entry.pluginId,
          seenAt: seenAt,
          existing: existing[id],
          albumArtist: albumArtist,
        ),
      );
    }

    _db.upsertTracks(rows);
    if (reloadLibrary) _library.reload();
    // Rows were written under a `plugin:<id>` origin, so a plugin library is a
    // different size than it was. Recorded rather than notified: every caller
    // of this notifies for its own reasons a line or two later, and a second
    // notification here would double every one of them.
    _librariesRevision++;
    return ids;
  }

  /// Registers plugin artwork for lazy, per-row loading.
  ///
  /// The whole point of putting them on disk is that [Track.artworkPath] stays
  /// a file path: `MusicArtwork`, `VinylDisc` and the poster's own palette all
  /// read one, in about twenty places, and none of them has to change to draw
  /// a plugin's cover.
  ///
  /// Failures are silent by design. A cover that would not download is a
  /// placeholder with the song's initials on it, which is exactly what an
  /// untagged file in the music folder already looks like — worth no message
  /// and certainly not worth failing a search over.
  /// [generation] is the search this batch belongs to, and null for a browse.
  /// A search's covers are dropped when the query has moved on — they are
  /// decoration on a list nobody is looking at any more — while a browse has no
  /// newer answer to be superseded by, so its covers always land.
  Future<void> _fillArtwork(
    List<({SwayveTrack track, String pluginId})> found,
  ) async {
    final wanted = <String, Uri>{};
    for (final entry in found) {
      final uri = pluginArtworkUri(entry.track);
      if (uri == null) continue;
      _pluginArtworkByTrack[entry.track.id.uri] = entry;
      wanted[entry.track.id.uri] = uri;
    }
    if (wanted.isEmpty) return;

    // Registration is intentionally the only work done here. The shared lazy
    // list asks for each item as Flutter builds it, so a 50-track result does
    // not download covers for rows the user never sees.
    // After the first viewport has had time to settle, the same bounded queue
    // gently warms the remaining results. A scroll that reaches one first
    // coalesces with this work; otherwise the user gets a complete page
    // without making the initial frame pay for it.
    unawaited(_idleArtworkBackfill(found));
    return;
  }

  Future<void> _idleArtworkBackfill(
    List<({SwayveTrack track, String pluginId})> found,
  ) async {
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    for (final entry in found) {
      if (!_idleArtworkBackfillScheduled.add(entry.track.id.uri)) continue;
      final row = _db.trackById(entry.track.id.uri);
      if (row == null || row.artworkPath != null) continue;
      // This is intentionally low priority: the download queue is shared with
      // viewport work, so newly visible rows continue to win by arriving first.
      await ensureArtwork(row, background: true);
    }
  }

  /// Starts the display-artwork request for one row that has entered the
  /// viewport (or Flutter's small list cache extent). The plugin thumbnail is
  /// published first; canonical enhancement is scheduled afterward.
  Future<void> ensureArtwork(Track track, {bool background = false}) async {
    final entry = _pluginArtworkByTrack[track.id];
    if (track.artworkPath != null) return;
    if (entry == null) {
      // Plugin rows survive process restarts, but their provider image URL is
      // intentionally not persisted in the ordinary Track schema. Recover it
      // lazily from the owning plugin only when this row is actually built.
      await refreshMissingArtwork(track);
      return;
    }
    final path = await _cacheOneCoalesced(
      track.id,
      pluginArtworkUri(entry.track)!,
      background: background,
    );
    if (path == null) return;
    final row = _db.trackById(track.id);
    if (row == null || row.artworkPath == path) return;
    _db.updateArtworkPath(track.id, path);
    _displayArtworkByTrack[track.id] = path;
    _library.reload();
    _scheduleCanonicalEnhancement(entry, existingPath: path);
  }

  /// Returns the plugin portrait already downloaded for an artist.
  String? artistArtworkPath(Artist artist) {
    for (final track in artist.tracks) {
      final id = track.artistMediaId;
      final path = id == null ? null : _pluginArtistArtwork[id];
      if (path != null) return path;
    }
    return null;
  }

  String? artworkPathFor(Track track) =>
      _displayArtworkByTrack[track.id] ?? track.artworkPath;

  String? albumArtworkPath(Album album) {
    for (final track in album.tracks) {
      final path = artworkPathFor(track);
      if (path != null) return path;
    }
    return null;
  }

  Future<void> ensureAlbumArtwork(Album album) async {
    if (albumArtworkPath(album) != null || album.tracks.isEmpty) return;
    await ensureArtwork(album.tracks.first);
  }

  /// Lazily asks the owning plugin for an artist portrait. The complete artist
  /// page is cached/coalesced by [openArtist], while the portrait itself is
  /// fetched separately and never blocks the artist list.
  Future<void> ensureArtistArtwork(Artist artist) async {
    String? id;
    for (final track in artist.tracks) {
      if (track.artistMediaId != null) {
        id = track.artistMediaId;
        break;
      }
    }
    if (id == null || artistArtworkPath(artist) != null) return;
    await _queueArtistLookup(id);
  }

  Future<void> _queueArtistLookup(String id) {
    final running = _artistLookupInFlight[id];
    if (running != null) return running;
    final state = _artists[id];
    if (state?.artist?.imagePath != null || state?.loading == true) {
      return Future<void>.value();
    }
    final completion = Completer<void>();
    _artistLookupQueue.add(() async {
      try {
        await openArtist(id);
        completion.complete();
      } catch (error, stack) {
        completion.completeError(error, stack);
      }
    });
    _artistLookupInFlight[id] = completion.future;
    completion.future.then(
      (_) => _artistLookupInFlight.remove(id),
      onError: (Object error, StackTrace stack) {
        _artistLookupInFlight.remove(id);
      },
    );
    _drainArtistLookups();
    return completion.future;
  }

  void _drainArtistLookups() {
    if (_artworkPaused) return;
    while (_activeArtistLookups < _artistLookupsAtATime &&
        _artistLookupQueue.isNotEmpty) {
      final lookup = _artistLookupQueue.removeAt(0);
      _activeArtistLookups++;
      unawaited(
        lookup().whenComplete(() {
          _activeArtistLookups--;
          _drainArtistLookups();
        }),
      );
    }
  }

  Future<String?> _cacheOneCoalesced(
    String mediaIdUri,
    Uri image, {
    bool background = false,
  }) {
    final key = '$mediaIdUri\u001f$image';
    final running = _pluginArtworkInFlight[key];
    if (running != null) return running;
    final job = _ArtworkDownloadJob(
      () => _cacheOne(mediaIdUri, image),
      background: background,
    );
    final future = job.future;
    _pluginArtworkInFlight[key] = future;
    future.then(
      (_) => _pluginArtworkInFlight.remove(key),
      onError: (Object error, StackTrace stack) {
        _pluginArtworkInFlight.remove(key);
      },
    );
    final firstBackground = _artworkDownloadQueue.indexWhere(
      (queued) => queued.background,
    );
    final insertAt = background || firstBackground < 0
        ? _artworkDownloadQueue.length
        : firstBackground;
    _artworkDownloadQueue.insert(insertAt, job);
    _drainArtworkDownloads();
    return future;
  }

  void _drainArtworkDownloads() {
    if (_artworkPaused) return;
    while (_activeArtworkDownloads < _artworkDownloadsAtATime &&
        _artworkDownloadQueue.isNotEmpty) {
      final download = _artworkDownloadQueue.removeAt(0);
      _activeArtworkDownloads++;
      unawaited(
        download.run().whenComplete(() {
          _activeArtworkDownloads--;
          _drainArtworkDownloads();
        }),
      );
    }
  }

  void _scheduleCanonicalEnhancement(
    ({SwayveTrack track, String pluginId}) entry, {
    required String existingPath,
  }) {
    final id = entry.track.id.uri;
    if (_canonicalEnhancementInFlight.containsKey(id)) return;
    final completer = _CanonicalEnhancementJob(() async {
      try {
        final resolver = _canonicalArtwork;
        if (resolver == null) return;
        final row = _db.trackById(id);
        final resolved = await resolver.resolve(
          row ??
              pluginTrackToTrack(
                entry.track,
                pluginId: entry.pluginId,
                seenAt: DateTime.now(),
              ),
          // Do not pass the plugin URL here. It was already displayed and
          // cached; passing it would download it again before metadata lookup.
          existingPath: row?.artworkPath ?? existingPath,
        );
        if (resolved == null) return;
        final current = _db.trackById(id);
        if (current == null || current.artworkPath == resolved.path) return;
        _db.updateArtworkPath(id, resolved.path);
        _library.reload();
        Log.info(
          LogSubsystem.artwork,
          'Progressively upgraded plugin artwork',
          data: {
            'trackId': id,
            'source': resolved.source.name,
            'confidence': resolved.confidence,
          },
        );
      } catch (error) {
        Log.debug(
          LogSubsystem.artwork,
          'Canonical artwork enhancement failed',
          data: {'trackId': id, 'error': error.runtimeType.toString()},
        );
      }
    });
    _canonicalEnhancementInFlight[id] = completer.future;
    _canonicalEnhancementQueue.add(completer.run);
    _drainCanonicalEnhancements();
  }

  void _drainCanonicalEnhancements() {
    if (_artworkPaused) return;
    while (_activeCanonicalEnhancements < _canonicalEnhancementsAtATime &&
        _canonicalEnhancementQueue.isNotEmpty) {
      final job = _canonicalEnhancementQueue.removeAt(0);
      _activeCanonicalEnhancements++;
      unawaited(
        job().whenComplete(() {
          _activeCanonicalEnhancements--;
          _drainCanonicalEnhancements();
        }),
      );
    }
  }

  /// Rechecks an already-filed plugin track's square artwork. This is needed
  /// for rows cached before canonical artwork resolution existed: playback
  /// must not keep showing an old YouTube thumbnail forever just because no
  /// new search result was opened.
  Future<void> ensureCanonicalArtwork(Track track) async {
    final resolver = _canonicalArtwork;
    if (resolver == null || !track.isPluginTrack) return;
    final resolved = await resolver.resolve(
      track,
      existingPath: track.artworkPath,
    );
    if (resolved == null) {
      // A failed enrichment is not a failed display candidate. Keep whatever
      // plugin artwork is already visible; MusicBrainz/TIDAL outage must not
      // turn a populated tile back into a blank one.
      return;
    }
    if (resolved.path == track.artworkPath) return;
    _db.updateArtworkPath(track.id, resolved.path);
    _library.reload();
    Log.info(
      LogSubsystem.artwork,
      'Updated cached track artwork',
      data: {'source': resolved.source.name, 'confidence': resolved.confidence},
    );
  }

  /// One cover on disk, or null when it could not be had.
  ///
  /// Keyed by the track's hash rather than by its album key, which is what
  /// scanned covers use. A plugin publishes artwork per item — a service's
  /// search results are thumbnails, not sleeves — so filing them by album
  /// would have twelve songs of an unknown album overwrite each other's cover
  /// in turn.
  Future<String?> _cacheOne(String mediaIdUri, Uri image) async {
    // The address is in the name, not only the song.
    //
    // A cache key has to cover everything that decides the contents, and this
    // one did not: the file was named after the song alone, so a plugin that
    // started publishing a better picture for a song already cached would
    // never be believed. Every phone that had ever drawn that row would keep
    // the old image for as long as the file survived — which is exactly what
    // happened when YouTube Music stopped serving a stretched video frame and
    // started serving the record's own sleeve.
    //
    // The previous file is left where it is rather than hunted down. It is a
    // few kilobytes, it is no longer referenced by any row, and it goes with
    // the rest when the plugin is switched off — see [_forget], which deletes
    // whatever `artworkPath` currently points at.
    final path = _paths.artworkFile(
      'plugin-${pluginArtworkKey(mediaIdUri)}-${_fingerprint(image)}',
    );
    final file = File(path);
    if (file.existsSync() && file.lengthSync() > 0) return path;

    try {
      final response = await _http.get(image).timeout(SwayveTimeouts.request);
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(response.bodyBytes);
      return path;
    } catch (_) {
      return null;
    }
  }

  // -------------------------------------------------------------- browsing

  /// What each plugin's own catalogue has given this phone so far, by plugin
  /// id. Absent until somebody opens the library.
  final Map<String, _Browse> _browses = {};

  /// Whether a page of [pluginId]'s catalogue is being fetched right now.
  bool isBrowsing(String pluginId) => _browses[pluginId]?.loading ?? false;

  /// Whether there is another page of [pluginId]'s catalogue to be had.
  bool hasMore(String pluginId) => _browses[pluginId]?.hasMore ?? false;

  /// Why [pluginId]'s catalogue could not be read, when it could not be.
  PluginFailure? browseFailure(String pluginId) => _browses[pluginId]?.failure;

  /// [pluginId]'s own real new-releases feed, most recent first, fetched
  /// once per session by [browse]. Empty when the plugin has not been
  /// browsed yet or has no such feed to answer with — a discovery shelf
  /// built from this never shows a chart mislabelled as new.
  List<String> newReleaseTrackIds(String pluginId) =>
      _browses[pluginId]?.newTrackIds ?? const [];

  /// [pluginId]'s own real popular/trending feed (or its natural order, when
  /// it has no chart), fetched once per session by [browse].
  List<String> trendingTrackIds(String pluginId) =>
      _browses[pluginId]?.trendingTrackIds ?? const [];

  /// Whether [pluginId] publishes a catalogue to browse at all.
  ///
  /// False both for a plugin that registered no [SwayveCatalogProvider] and
  /// for one that is not running — the library page needs to tell "there is
  /// nothing to list here" apart from "nothing has been listed yet", and they
  /// are different sentences.
  bool canBrowse(String pluginId) =>
      _entryFor(pluginId)?.context.registeredCatalogProviders.isNotEmpty ??
      false;

  /// Fills a plugin's library with what it publishes, if it has not already.
  ///
  /// This is what makes a plugin library a library rather than a search cache.
  /// Until it ran, the only thing that ever wrote a `plugin:<id>` row was
  /// [search] — so opening YouTube Music before typing anything showed a
  /// connected source with nothing in it, which is a true statement about the
  /// track table and a false one about the service.
  ///
  /// Idempotent per session: a first page is fetched once and then left alone,
  /// so returning to the page does not re-ask a feed that has not changed and
  /// does not reshuffle the shelf under somebody's thumb. A failure clears that
  /// mark, so the next visit — or the retry the page offers — tries again.
  Future<void> browse(String pluginId) => _browse(pluginId, more: false);

  /// Takes the next page of [pluginId]'s catalogue.
  ///
  /// Separate from [browse] rather than a flag on it, because the two are
  /// asked by different things: the first page by opening a library, the rest
  /// by somebody deciding they want more of it.
  Future<void> browseMore(String pluginId) => _browse(pluginId, more: true);

  Future<void> _browse(String pluginId, {required bool more}) async {
    final entry = _entryFor(pluginId);
    if (entry == null) return;

    final providers = entry.context.registeredCatalogProviders;
    final state = _browses.putIfAbsent(pluginId, _Browse.new);
    if (state.loading) return;
    if (more ? !state.hasMore : state.asked) return;
    if (providers.isEmpty) {
      // Nothing to ask. Marked as asked so the page stops waiting on an answer
      // that is never coming and says what it actually knows instead.
      state.asked = true;
      return;
    }

    // A first page starts every provider over. Anything else would have a
    // retry after a failure resume from a cursor the failed call never
    // returned.
    final cursors = more
        ? state.cursors
        : List<String?>.filled(providers.length, null);
    state
      ..loading = true
      ..asked = true
      ..failure = null;
    // Deferred rather than called directly: `browse` is invoked straight out
    // of `LibraryDetailScreen.initState`, which runs while that widget's own
    // ancestors are still mid-build, and a `ChangeNotifier` calling
    // `notifyListeners` synchronously in that window throws ("setState() or
    // markNeedsBuild() called during build") the moment any `Provider`
    // consumer above it tries to mark itself dirty. A microtask still fires
    // before the next frame — nobody watching `loading` sees a stale value —
    // but only after the build that started this call has finished.
    scheduleMicrotask(notifyListeners);

    final cancel = _Deadline();
    final found = <({SwayveTrack track, String pluginId})>[];
    var next = cursors;
    PluginFailure? failure;

    /// One round of asking every provider that still has somewhere to go.
    Future<List<SwayvePage<SwayveTrack>>> ask(SwayveSortOrder? sort) =>
        Future.wait([
          for (var i = 0; i < providers.length; i++)
            // A provider that has already reached its end is not asked again,
            // and answers this round with an empty page so the cursor list
            // stays index-aligned with the providers it describes.
            if (more && cursors[i] == null)
              Future.value(const SwayvePage<SwayveTrack>())
            else
              providers[i].tracks(
                SwayveBrowseRequest(
                  limit: _browseLimit,
                  cursor: cursors[i],
                  sort: sort,
                ),
                cancel: cancel,
              ),
        ]).timeout(SwayveTimeouts.operation);

    try {
      // What is popular, asked for by name. A library page opening onto what a
      // service is playing most is the closest thing to a front page that can
      // be built without watching anybody: a chart is a fact about a lot of
      // other people, not a profile of this one, and it needs no history, no
      // identity and no account to answer.
      //
      // It is a hint, not an instruction — the SDK is explicit that a provider
      // which cannot order this way returns its natural order rather than
      // failing — so the fallback below is for the provider that answers the
      // question with nothing rather than for the one that refuses it.
      var sort = more ? state.sort : SwayveSortOrder.popular;
      var pages = await ask(sort);

      if (!more && pages.every((page) => page.isEmpty)) {
        // Nothing popular to show. Rather than leave the page empty, take
        // whatever this source lists by default: a service with no chart still
        // has a catalogue, and "we asked the wrong question" is not something
        // to make somebody read an empty screen over.
        sort = null;
        pages = await ask(sort);
      }
      // Held so that every later page is taken from the same ordering the
      // first one was. A cursor belongs to the listing that produced it, and
      // continuing a chart with a request for the default order is asking one
      // feed to carry on from another feed's bookmark.
      state.sort = sort;

      next = [for (final page in pages) page.cursor];
      for (final page in pages) {
        for (final track in page.items) {
          found.add((track: track, pluginId: pluginId));
        }
      }
      if (!more) state.trendingTrackIds = _rankedIds(pages);

      // A plugin's real new-releases feed, asked for separately from the
      // chart above and under a different name — [SwayveSortOrder.popular]
      // and [.recent] answer different questions, and folding one under the
      // other's fallback is how a shelf labelled "New" ends up showing a
      // chart. First page only: new releases are a bounded front-page list
      // on every service that publishes one, not something to page through,
      // so there is no cursor here for [browseMore] to carry on from.
      // Unlike the chart above, a provider with nothing here gets no
      // fallback — showing a chart under this shelf's name would be exactly
      // the mistake this fetch exists to avoid.
      if (!more) {
        try {
          final newPages = await Future.wait([
            for (final provider in providers)
              provider.tracks(
                const SwayveBrowseRequest(
                  limit: _browseLimit,
                  sort: SwayveSortOrder.recent,
                ),
                cancel: cancel,
              ),
          ]).timeout(SwayveTimeouts.operation);
          state.newTrackIds = _rankedIds(newPages);
          for (final page in newPages) {
            for (final track in page.items) {
              found.add((track: track, pluginId: pluginId));
            }
          }
        } catch (_) {
          // The chart above already answered for this visit; a new-releases
          // feed that failed leaves that shelf empty rather than dragging
          // down an otherwise-successful browse.
        }
      }
    } catch (error) {
      // The host's own deadline, applied regardless of what the plugin did
      // with the token — the same contract [_searchOne] works to.
      cancel.cancel();
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'browse',
        ),
      );
    }

    state
      ..loading = false
      ..failure = failure
      // Cleared on failure so that reopening the library asks again. A page
      // that failed once is the ordinary condition of a phone that changed
      // network mid-fetch, and it must not become permanent.
      ..asked = failure == null
      ..cursors = next;

    if (found.isNotEmpty) _file(found);
    notifyListeners();
    if (found.isNotEmpty) unawaited(_fillArtwork(found));
  }

  /// The ids [pages] hold, most-favoured first, with any id a page repeats —
  /// which the SDK does not forbid — kept only at its first appearance.
  List<String> _rankedIds(List<SwayvePage<SwayveTrack>> pages) {
    final seen = <String>{};
    final ids = <String>[];
    for (final page in pages) {
      for (final track in page.items) {
        if (seen.add(track.id.uri)) ids.add(track.id.uri);
      }
    }
    return ids;
  }

  // ---------------------------------------------------------------- albums

  /// Which releases have been looked up, so one is fetched once per session.
  final Map<String, _Browse> _albums = {};

  /// Track ids [refreshIfBlankArtist] has already tried once this session, so
  /// a page that gets rebuilt (rotation, a rebuild the store triggers for an
  /// unrelated reason) does not search the same title again on every frame.
  final Set<String> _blankArtistRefreshed = {};

  /// Whether [albumId]'s listing is being fetched right now.
  bool isOpeningAlbum(String albumId) => _albums[albumId]?.loading ?? false;

  /// Why [albumId]'s listing could not be read, when it could not be.
  PluginFailure? albumFailure(String albumId) => _albums[albumId]?.failure;

  /// Resolves the release behind a plugin track before a track row opens its
  /// album context.
  ///
  /// Search answers are allowed to be deliberately thin. In particular, a
  /// provider may return a playable track with an album title but without the
  /// album's navigable id. Do not turn that partial answer into a synthetic
  /// single: first ask the plugin's own enrichment contract, then reconcile an
  /// exact source id through search. Title/artist similarity is never enough
  /// here; remixes, live cuts and clean/explicit variants must remain distinct.
  ///
  /// Returns the refreshed row when a canonical album was found. The caller
  /// can then route using [Track.albumKey], which will be the id-prefixed form
  /// and cause [openAlbum] to load the real release listing.
  Future<Track?> resolveTrackRelease(Track track) async {
    if (!track.isPluginTrack || track.albumId != null) return track;

    final mediaId = SwayveMediaId.tryParse(track.mediaId ?? track.id);
    final entry = mediaId == null ? null : _entryFor(mediaId.pluginId);
    if (entry == null) return null;

    final described = trackToPluginTrack(track, localPluginId: entry.plugin.id);
    final cancel = _Deadline();
    try {
      for (final provider in entry.context.registeredMetadataProviders) {
        final enriched = await provider
            .enrichTrack(described, cancel: cancel)
            .timeout(SwayveTimeouts.operation);
        if (enriched?.id == mediaId && enriched?.album?.id != null) {
          _file([(track: enriched!, pluginId: entry.plugin.id)]);
          return _library.trackById(track.id);
        }
      }

      // Some catalogues expose the relationship on their normal search
      // result, but omit it from the first response that produced the row.
      // The source id match is the identity check; no fuzzy merge occurs.
      for (final provider in entry.context.registeredSearchProviders) {
        final result = await provider
            .search(
              SwayveSearchQuery(
                text: track.title,
                kinds: const {SwayveSearchKind.track},
                limit: _searchLimit,
              ),
              cancel: cancel,
            )
            .timeout(SwayveTimeouts.operation);
        for (final candidate in result.tracks) {
          if (candidate.id == mediaId && candidate.album?.id != null) {
            _file([(track: candidate, pluginId: entry.plugin.id)]);
            return _library.trackById(track.id);
          }
        }
      }
    } catch (_) {
      cancel.cancel();
    }
    cancel.cancel();
    return null;
  }

  /// Fetches a release's real track listing from the plugin that published it.
  ///
  /// [albumId] is the album's own media id, as `Track.albumId` carries it.
  ///
  /// ## Why an album page cannot be assembled from what is already here
  ///
  /// Swayve derives albums from the tracks it holds, which is exactly right for
  /// a music folder — the files *are* the library. It is wrong for a service,
  /// where the library is out on the internet and this phone holds whatever a
  /// search happened to drag back. An album page built that way shows the three
  /// songs somebody searched for and silently omits the other nine, and there
  /// is nothing on screen to say that is what happened.
  ///
  /// So the release is asked for. What comes back also carries the two things
  /// no per-song answer can: the album's own id, which is what stops one record
  /// from grouping as three when a guest is credited on two songs, and its own
  /// artist, which is what a record is filed under rather than what each song
  /// is credited to.
  ///
  /// Fetched once per session, and a failure clears that mark so reopening the
  /// page tries again — the same contract [browse] works to, for the same
  /// reason.
  Future<void> openAlbum(String albumId) async {
    final id = SwayveMediaId.tryParse(albumId);
    if (id == null) return;
    final entry = _entryFor(id.pluginId);
    if (entry == null) return;

    final providers = entry.context.registeredCatalogProviders;
    final state = _albums.putIfAbsent(albumId, _Browse.new);
    if (state.loading || state.asked) return;
    if (providers.isEmpty) {
      state.asked = true;
      return;
    }

    state
      ..loading = true
      ..asked = true
      ..failure = null;
    // See the matching comment in `_browse`: `openAlbum` is called from
    // `AlbumDetailScreen.initState`, so a synchronous `notifyListeners` here
    // hits the same "during build" crash.
    scheduleMicrotask(notifyListeners);

    final cancel = _Deadline();
    SwayveAlbum? release;
    List<SwayveTrack> tracks = const <SwayveTrack>[];
    String? albumArtist;
    PluginFailure? failure;

    try {
      // The first provider that knows this release wins. A plugin registering
      // several catalogues is unusual, but the SDK permits it, and `album`
      // answers null rather than throwing for an id it did not mint — which is
      // precisely the signal to ask the next one.
      for (final provider in providers) {
        release = await provider
            .album(id, cancel: cancel)
            .timeout(SwayveTimeouts.operation);
        if (release != null) break;
      }
      if (release != null) {
        tracks = release.tracks;
        // The release's own credit, handed to every row it holds. Empty
        // stays null so the mapper keeps its per-song fallback rather than
        // filing the whole record under a blank name.
        final credit = release.artistsLabel.trim();
        albumArtist = credit.isEmpty ? null : credit;
      } else {
        // Not every release a service holds is an album — SoundCloud in
        // particular keeps plain playlists (mixes, a user's own sets)
        // genuinely distinct from `is_album` releases, and `album` above
        // answers null for one on purpose rather than guessing. This id is
        // still a real collection somewhere, though, so a plugin that
        // registered a playlist reader gets the same one chance to claim it
        // — with no single artist to credit the whole page to, unlike an
        // album, so `albumArtist` stays null and every row keeps its own.
        for (final provider in entry.context.registeredPlaylistProviders) {
          final page = await provider
              .playlistTracks(
                id,
                const SwayveBrowseRequest(limit: _browseLimit),
              )
              .timeout(SwayveTimeouts.operation);
          if (page.items.isNotEmpty) {
            tracks = page.items;
            break;
          }
        }
      }
    } catch (error) {
      cancel.cancel();
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'album',
        ),
      );
    }

    state
      ..loading = false
      ..failure = failure
      ..asked = failure == null;

    if (tracks.isNotEmpty) {
      final found = [
        for (final track in tracks) (track: track, pluginId: entry.plugin.id),
      ];
      _file(found, albumArtist: albumArtist);
      unawaited(_fillArtwork(found));
    }
    notifyListeners();
  }

  /// Re-asks a plugin for one track's own metadata when [track] is filed with
  /// no artist, and re-files it if a name comes back.
  ///
  /// A single names no real release, so [openAlbum] never runs for it — and
  /// nothing else in this class ever revisits a track once its row exists.
  /// That is fine for a row a plugin described correctly, and it means a row
  /// filed with a blank artist — a fetch that landed partway, a row written
  /// before this plugin published a name for it — carries that gap forever
  /// with no path back to correct. This is the one place that gives it one.
  ///
  /// There is no per-id lookup in the SDK's catalog surface, so the track's
  /// own title stands in for one: it is searched again and matched back by
  /// id, which is the same route by which an ordinary re-search already
  /// overwrites a stale name (`_file`'s upsert never erases a real one with a
  /// blank one, but a blank can always be replaced). Tried at most once per id
  /// per session and silent about a failure — this is a small correction
  /// running behind an already-drawn row, not an operation with a state of
  /// its own to show.
  Future<void> refreshIfBlankArtist(Track track) async {
    if (!track.isPluginTrack || track.artist.trim().isNotEmpty) return;
    if (!_blankArtistRefreshed.add(track.id)) return;

    final mediaId = SwayveMediaId.tryParse(track.id);
    final entry = mediaId == null ? null : _entryFor(mediaId.pluginId);
    if (entry == null) return;
    final providers = entry.context.registeredSearchProviders;
    if (providers.isEmpty) return;

    final cancel = _Deadline();
    try {
      for (final provider in providers) {
        final result = await provider
            .search(
              SwayveSearchQuery(
                text: track.title,
                kinds: const {SwayveSearchKind.track},
                limit: _searchLimit,
              ),
              cancel: cancel,
            )
            .timeout(SwayveTimeouts.operation);
        SwayveTrack? match;
        for (final candidate in result.tracks) {
          if (candidate.id.uri == track.id) {
            match = candidate;
            break;
          }
        }
        if (match != null && match.artists.isNotEmpty) {
          _file([(track: match, pluginId: entry.plugin.id)]);
          notifyListeners();
          return;
        }
      }
    } catch (_) {
      // Best-effort. A row that could not be corrected just stays as it was,
      // the same answer a working plugin gives for a track it truly has no
      // artist for.
      cancel.cancel();
    }
  }

  /// Ids whose missing cover this session has already gone looking for.
  /// Companion to [_blankArtistRefreshed], and kept for the same reason: a
  /// correction that runs behind an already-drawn row must not become a
  /// request per rebuild.
  final Set<String> _artworkRefetched = <String>{};

  /// Goes and gets the cover for a plugin row whose cached file has gone.
  ///
  /// Called by `ArtworkRecovery` after it has confirmed the file is absent and
  /// cleared the rows that named it — see that class for why the two halves
  /// are split, and why this one is optional.
  ///
  /// The route is the same one [refreshIfBlankArtist] takes and for the same
  /// reason: this catalogue does not retain the [SwayveTrack] a row was minted
  /// from, so the *remote address* of the picture is not recoverable from the
  /// library. What is recoverable is the row's media id, and searching the
  /// plugin for the row's own title and matching back by id is how a plugin
  /// item is re-obtained anywhere else in this class.
  ///
  /// [_fillArtwork] then does the actual work, and does it correctly by
  /// construction: the cache file is named for the image URL's fingerprint, so
  /// a plugin that has since started publishing a better picture lands on a
  /// new name rather than trusting the empty space where the old one was.
  ///
  /// Silent about failure, like every other best-effort correction here. A
  /// cover that could not be had leaves a row showing the same placeholder it
  /// is already showing.
  Future<void> refreshMissingArtwork(Track track) async {
    if (!track.isPluginTrack) return;
    if (!_artworkRefetched.add(track.id)) return;

    final mediaId = SwayveMediaId.tryParse(track.id);
    final entry = mediaId == null ? null : _entryFor(mediaId.pluginId);
    if (entry == null) return;
    final providers = entry.context.registeredSearchProviders;
    if (providers.isEmpty) return;

    final cancel = _Deadline();
    try {
      for (final provider in providers) {
        final result = await provider
            .search(
              SwayveSearchQuery(
                text: track.title,
                kinds: const {SwayveSearchKind.track},
                limit: _searchLimit,
              ),
              cancel: cancel,
            )
            .timeout(SwayveTimeouts.operation);
        for (final candidate in result.tracks) {
          if (candidate.id.uri != track.id) continue;
          if (pluginArtworkUri(candidate) == null) return;
          await _fillArtwork([(track: candidate, pluginId: entry.plugin.id)]);
          final current = _db.trackById(track.id);
          await ensureArtwork(current ?? track);
          notifyListeners();
          return;
        }
      }
    } catch (_) {
      cancel.cancel();
    }
  }

  // ---------------------------------------------------------------- artists

  /// What each artist's own plugin has published about them, keyed by the
  /// artist's media id. Absent until [openArtist] has been asked.
  final Map<String, _ArtistDetail> _artists = {};

  /// Whether [artistMediaId]'s page is being fetched right now.
  bool isOpeningArtist(String artistMediaId) =>
      _artists[artistMediaId]?.loading ?? false;

  /// Why [artistMediaId]'s page could not be read, when it could not be.
  PluginFailure? artistFailure(String artistMediaId) =>
      _artists[artistMediaId]?.failure;

  /// The artist's own page as the plugin that publishes them describes it.
  ///
  /// Null before [openArtist] has answered, for an artist whose plugin does
  /// not know them, and — permanently — for the overwhelming majority of an
  /// ordinary library, which is files on a disk that no service ever named.
  /// Every caller has to draw a good page without this; see [openArtist].
  PluginArtist? artistDetail(String artistMediaId) =>
      _artists[artistMediaId]?.artist;

  /// Fetches an artist's own page from the plugin that credits them.
  ///
  /// [artistMediaId] is the artist's own plugin media id, as
  /// `Track.artistMediaId` carries it — the host never resolves a name back to
  /// an id itself, because an `Artist`'s key is a normalised *name* and two
  /// services' artists can share one.
  ///
  /// ## Why an artist page cannot be assembled from what is already here
  ///
  /// Exactly [openAlbum]'s argument, one level up. Swayve derives an artist
  /// from the tracks it holds, which is the truth about a music folder and a
  /// half-truth about a service: the songs on this phone are whatever a search
  /// happened to drag back, so "Songs" is an alphabetical list of the handful
  /// somebody looked for and every release nobody has played yet is simply
  /// absent. What the service knows and this app cannot work out — which songs
  /// are actually this artist's biggest, what a photograph of *them* looks
  /// like as opposed to one of their sleeves, how many people listen — arrives
  /// only by asking.
  ///
  /// The answer is additive and never load-bearing. An artist with no plugin
  /// behind them is the common case in this app, and their page is exactly as
  /// good as it was before this method existed: nothing here is required for
  /// the screen to draw, and every caller treats a null answer as "no extra
  /// facts" rather than as an error.
  ///
  /// Fetched once per session, and a failure clears that mark so reopening the
  /// page tries again — the same contract [browse] and [openAlbum] work to,
  /// and the same distinction [visualFor] draws for the same reason: a plugin
  /// that *threw* has told us nothing about this artist, while one that
  /// answered null has told us something worth remembering.
  Future<void> openArtist(String artistMediaId) async {
    final id = SwayveMediaId.tryParse(artistMediaId);
    if (id == null) return;
    final entry = _entryFor(id.pluginId);
    if (entry == null) return;

    final providers = entry.context.registeredCatalogProviders;
    final state = _artists.putIfAbsent(artistMediaId, _ArtistDetail.new);
    if (state.loading || state.asked) return;
    if (providers.isEmpty) {
      // Nothing to ask. Marked as asked so a page watching this stops waiting
      // on an answer that is never coming.
      state.asked = true;
      return;
    }

    state
      ..loading = true
      ..asked = true
      ..failure = null;
    // See the matching comment in `_browse`: `openArtist` is called from an
    // artist page's `initState`, so a synchronous `notifyListeners` here hits
    // the same "during build" crash.
    scheduleMicrotask(notifyListeners);

    final cancel = _Deadline();
    SwayveArtist? found;
    PluginFailure? failure;

    try {
      // The first provider that knows this artist wins, mirroring
      // [openAlbum]'s "first provider that knows this release" — a plugin
      // registering several catalogues is unusual, but the SDK permits it, and
      // `artist` answers null rather than throwing for an id it did not mint,
      // which is precisely the signal to ask the next one.
      for (final provider in providers) {
        found = await provider
            .artist(id, cancel: cancel)
            .timeout(SwayveTimeouts.operation);
        if (found != null) break;
      }
    } catch (error) {
      cancel.cancel();
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'artist',
        ),
      );
    }

    // Every song on the page, filed in one statement rather than one per
    // shelf. `_file` reloads the library when it returns, and an artist page
    // with a top-songs shelf and a videos shelf would otherwise re-read and
    // re-group the whole table twice for one visit.
    final songs = found == null
        ? const <({SwayveTrack track, String pluginId})>[]
        : [
            for (final section in found.sections)
              for (final track in section.tracks)
                (track: track, pluginId: entry.plugin.id),
          ];
    if (songs.isNotEmpty) _file(songs);

    state
      ..loading = false
      ..failure = failure
      ..asked = failure == null
      ..artist = found == null
          ? null
          : PluginArtist(
              pluginId: entry.plugin.id,
              pluginName: entry.plugin.name,
              artist: found,
              shelves: [
                for (final section in found.sections)
                  PluginArtistShelf(
                    kind: section.kind,
                    title: section.title,
                    // The ids the rows were filed under, in the provider's own
                    // order. Taken from the section rather than from `_file`'s
                    // return, which is one deduplicated list for the whole page
                    // and has no idea which shelf a row came off.
                    trackIds: [
                      for (final track in section.tracks) track.id.uri,
                    ],
                    albums: section.albums,
                    artists: section.artists,
                    playlists: section.playlists,
                  ),
              ],
            );

    notifyListeners();
    if (songs.isNotEmpty) unawaited(_fillArtwork(songs));
    if (found != null) unawaited(_fillArtistPictures(artistMediaId, found));
  }

  /// Puts an artist's portrait and banner on disk, then says so.
  ///
  /// A second phase rather than part of the fetch above, because the shelves
  /// are the page and two image downloads are not worth holding them behind:
  /// the songs, the counts and the discography paint as soon as the browse
  /// answers, and the pictures arrive into the header a moment later.
  ///
  /// Cached to files for the reason [_cacheOne] gives — the whole interface
  /// draws artwork from a path, `PosterHeader` reads one to derive the page's
  /// colour from it, and a remote address would mean teaching every one of
  /// those to fetch. The two share the artist's media id as their cache key
  /// and are told apart by [_cacheOne]'s own address fingerprint, so a portrait
  /// and a banner for one artist never overwrite each other.
  Future<void> _fillArtistPictures(
    String artistMediaId,
    SwayveArtist artist,
  ) async {
    final image = artist.image?.uri;
    final banner = artist.banner?.uri;
    if (image == null && banner == null) return;

    final paths = await Future.wait([
      image == null
          ? Future<String?>.value()
          : _cacheOneCoalesced(artistMediaId, image),
      banner == null
          ? Future<String?>.value()
          : _cacheOneCoalesced(artistMediaId, banner),
    ]);
    if (paths.every((path) => path == null)) return;

    final state = _artists[artistMediaId];
    final current = state?.artist;
    // The lookup can have been forgotten under us — the plugin was switched
    // off, or `invalidate` cleared it — while two images were downloading.
    if (state == null || current == null) return;
    final portrait = paths[0];
    if (portrait != null) _pluginArtistArtwork[artistMediaId] = portrait;
    state.artist = current.copyWith(imagePath: portrait, bannerPath: paths[1]);
    notifyListeners();
  }

  // -------------------------------------------------------- artist activity

  /// What an artist's own plugin has said about their public activity —
  /// tracks they liked, tracks they reposted — keyed by the artist's media
  /// id. Absent until [openArtistActivity] has been asked.
  final Map<String, _ArtistActivity> _artistActivity = {};

  /// Whether [artistMediaId]'s activity is being fetched right now.
  bool isOpeningArtistActivity(String artistMediaId) =>
      _artistActivity[artistMediaId]?.loading ?? false;

  /// Why [artistMediaId]'s activity could not be read, when it could not be.
  PluginFailure? artistActivityFailure(String artistMediaId) =>
      _artistActivity[artistMediaId]?.failure;

  /// The ids of the tracks [artistMediaId] has liked, best first, once
  /// fetched. Empty before [openArtistActivity] has answered.
  List<String> likedTrackIdsFor(String artistMediaId) =>
      _artistActivity[artistMediaId]?.likedTrackIds ?? const [];

  /// The ids of the tracks [artistMediaId] has reposted, best first, once
  /// fetched. Empty before [openArtistActivity] has answered.
  List<String> repostedTrackIdsFor(String artistMediaId) =>
      _artistActivity[artistMediaId]?.repostedTrackIds ?? const [];

  /// Whether either feed has another page to be had.
  bool hasMoreArtistActivity(String artistMediaId, {required bool reposts}) {
    final state = _artistActivity[artistMediaId];
    if (state == null) return false;
    return reposts ? state.repostedCursor != null : state.likedCursor != null;
  }

  /// Fills an artist's liked and reposted shelves with what their own
  /// plugin publishes, if it has not already.
  ///
  /// Mirrors [openAlbum]'s reasoning entirely: nobody typed anything, this is
  /// a service's own public record of what one of its users did, and it is
  /// fetched once per session rather than re-asked every time the artist page
  /// is reopened. A failure clears the mark so the page's retry tries again.
  ///
  /// [artistMediaId] is the artist's own plugin media id — see
  /// `Track.artistMediaId` for where that comes from. Silently does nothing
  /// for an id this app cannot parse, a plugin that is not running, or one
  /// that registered no [SwayveArtistActivityProvider] — the same "nothing to
  /// show" a page with no capability gets from never having called this at
  /// all.
  Future<void> openArtistActivity(String artistMediaId) async {
    final id = SwayveMediaId.tryParse(artistMediaId);
    if (id == null) return;
    final entry = _entryFor(id.pluginId);
    if (entry == null) return;

    final providers = entry.context.registeredArtistActivityProviders;
    final state = _artistActivity.putIfAbsent(
      artistMediaId,
      _ArtistActivity.new,
    );
    if (state.loading || state.asked) return;
    if (providers.isEmpty) {
      state.asked = true;
      return;
    }

    await _loadArtistActivity(artistMediaId, id, entry, providers, more: false);
  }

  /// Takes the next page of one of [artistMediaId]'s two feeds.
  ///
  /// Separate from [openArtistActivity] and asked per feed, because "See all"
  /// on the Reposts shelf has no reason to also page the Likes shelf nobody
  /// asked to see more of.
  Future<void> loadMoreArtistActivity(
    String artistMediaId, {
    required bool reposts,
  }) async {
    final state = _artistActivity[artistMediaId];
    if (state == null || state.loading) return;
    if (reposts ? state.repostedCursor == null : state.likedCursor == null) {
      return;
    }
    final id = SwayveMediaId.tryParse(artistMediaId);
    if (id == null) return;
    final entry = _entryFor(id.pluginId);
    if (entry == null) return;
    final providers = entry.context.registeredArtistActivityProviders;
    if (providers.isEmpty) return;

    await _loadArtistActivity(
      artistMediaId,
      id,
      entry,
      providers,
      more: true,
      onlyReposts: reposts,
    );
  }

  Future<void> _loadArtistActivity(
    String artistMediaId,
    SwayveMediaId id,
    ({InstalledPlugin plugin, PluginHostContext context}) entry,
    List<SwayveArtistActivityProvider> providers, {
    required bool more,
    bool? onlyReposts,
  }) async {
    final state = _artistActivity[artistMediaId]!;
    state
      ..loading = true
      ..asked = true
      ..failure = null;
    // See the matching comment in `_browse`: `openArtistActivity` is called
    // from an artist page's `initState`, so a synchronous `notifyListeners`
    // here hits the same "during build" crash.
    scheduleMicrotask(notifyListeners);

    final cancel = _Deadline();
    final likedFound = <({SwayveTrack track, String pluginId})>[];
    final repostedFound = <({SwayveTrack track, String pluginId})>[];
    PluginFailure? failure;

    try {
      // The first provider that answers wins, mirroring `openAlbum`'s "first
      // provider that knows this release" — a plugin registering more than
      // one activity source is unusual but permitted.
      final provider = providers.first;
      if (onlyReposts != true) {
        final page = await provider
            .likedTracks(
              id,
              SwayveBrowseRequest(
                limit: _browseLimit,
                cursor: more ? state.likedCursor : null,
              ),
              cancel: cancel,
            )
            .timeout(SwayveTimeouts.operation);
        for (final track in page.items) {
          likedFound.add((track: track, pluginId: entry.plugin.id));
        }
        state.likedCursor = page.cursor;
      }
      if (onlyReposts != false) {
        final page = await provider
            .repostedTracks(
              id,
              SwayveBrowseRequest(
                limit: _browseLimit,
                cursor: more ? state.repostedCursor : null,
              ),
              cancel: cancel,
            )
            .timeout(SwayveTimeouts.operation);
        for (final track in page.items) {
          repostedFound.add((track: track, pluginId: entry.plugin.id));
        }
        state.repostedCursor = page.cursor;
      }
    } catch (error) {
      cancel.cancel();
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'artist activity',
        ),
      );
    }

    state
      ..loading = false
      ..failure = failure
      ..asked = failure == null;

    if (likedFound.isNotEmpty) {
      final ids = _file(likedFound);
      state.likedTrackIds = more ? [...state.likedTrackIds, ...ids] : ids;
    }
    if (repostedFound.isNotEmpty) {
      final ids = _file(repostedFound);
      state.repostedTrackIds = more ? [...state.repostedTrackIds, ...ids] : ids;
    }
    notifyListeners();
    if (likedFound.isNotEmpty || repostedFound.isNotEmpty) {
      unawaited(_fillArtwork([...likedFound, ...repostedFound]));
    }
  }

  // ---------------------------------------------------------- liked songs

  /// How far each plugin's own liked-songs shelf has been synced, by plugin
  /// id. Absent until [syncLikedSongs] has been asked, exactly like
  /// [_browses] and [_artistActivity] before it.
  final Map<String, _LikedSync> _likedSync = {};

  /// Whether [pluginId]'s liked songs are being fetched right now.
  bool isSyncingLikedSongs(String pluginId) =>
      _likedSync[pluginId]?.loading ?? false;

  /// Whether there is another page of [pluginId]'s liked songs to be had.
  bool hasMoreLikedSongs(String pluginId) =>
      _likedSync[pluginId]?.hasMore ?? false;

  /// Why [pluginId]'s liked songs could not be synced, when they could not
  /// be.
  ///
  /// This and [authStateFor] answer different questions that can both be
  /// true at once: a sync can fail because the network hiccupped (this,
  /// alone) or because the session itself went bad, which the plugin reports
  /// on its own `authStateChanges` and which shows up as [authStateFor]
  /// moving to `expired`/`failed` alongside this failure. The settings screen
  /// reads both rather than trying to infer one from the other.
  PluginFailure? likedSongsSyncFailure(String pluginId) =>
      _likedSync[pluginId]?.failure;

  /// The ids of [pluginId]'s own liked songs, in the order the plugin gave
  /// them, once [syncLikedSongs] has answered. Empty before that, and for a
  /// plugin with no [SwayveLibraryProvider] at all.
  List<String> likedSongsTrackIds(String pluginId) =>
      _likedSync[pluginId]?.trackIds ?? const [];

  /// Fills [pluginId]'s liked-songs library with what its own
  /// [SwayveLibraryProvider] publishes, if it has not already this session.
  ///
  /// This is what turns a signed-in session into a library somebody can
  /// actually see: [_watchAuth] calls this the moment a plugin reports
  /// `signedIn`, so the ordinary path to a filled "My &lt;Service&gt;"
  /// library is signing in, not remembering to open a screen that happens to
  /// fetch it.
  /// Idempotent per session for the same reason [browse] is — a plugin's
  /// liked songs do not need re-fetching every time this is asked for again
  /// this session; see [resyncLikedSongs] for the path that ignores that.
  ///
  /// Pages all the way through, not just the first — see
  /// [_syncLikedToCompletion] for why "signed in" has to mean "the whole
  /// library", not "the first hundred songs and a button somebody has to
  /// find".
  Future<void> syncLikedSongs(String pluginId) =>
      _syncLikedToCompletion(pluginId);

  /// Takes the next page of [pluginId]'s liked songs.
  ///
  /// What `Load more` calls directly — under ordinary sign-in, [syncLikedSongs]
  /// has already paged through everything itself, so by the time anyone can
  /// see that button, it means "the last automatic page failed; try the next
  /// one" rather than "here is the rest, load it yourself".
  Future<void> syncMoreLikedSongs(String pluginId) =>
      _syncLiked(pluginId, more: true);

  /// Re-fetches [pluginId]'s liked songs from the start, ignoring whatever
  /// "already synced this session" bookkeeping [syncLikedSongs] otherwise
  /// honours.
  ///
  /// The one place asking again on purpose is exactly right: a
  /// pull-to-refresh is the user saying "check again", and applying the
  /// once-per-session guard to that gesture would make the one gesture whose
  /// entire meaning is "re-ask" the one gesture that quietly does nothing.
  /// Pages to completion for the same reason [syncLikedSongs] does.
  Future<void> resyncLikedSongs(String pluginId) {
    _likedSync.remove(pluginId);
    return _syncLikedToCompletion(pluginId);
  }

  /// A pathological-response safety valve on how many pages
  /// [_syncLikedToCompletion] will follow in one go — not a real-world
  /// limit. A plugin's own page size is whatever it answers with regardless
  /// of [_browseLimit]'s hint (YouTube Music's has been observed at roughly
  /// a hundred items), so this is tens of thousands of liked songs at
  /// minimum; nothing about a genuine account should ever reach it, only a
  /// plugin whose continuation cursor never actually terminates.
  static const int _maxLikedSyncPages = 500;

  /// How often [_syncLikedToCompletion] reloads the library while paging.
  ///
  /// Not every page — see [_file]'s `reloadLibrary` doc for why — but not only
  /// at the very end either, so somebody watching a five-figure library come
  /// in still sees it grow rather than staring at an empty list until the
  /// last page lands.
  static const int _likedSyncReloadEveryPages = 10;

  /// Pages through the whole of [pluginId]'s liked songs rather than
  /// stopping after one page and leaving the rest behind a `Load more`
  /// button nobody asked to find. The moment this is meant to serve —
  /// signing in and having your library actually be there — is exactly the
  /// moment `[syncLikedSongs]`'s own doc comment describes; stopping at
  /// [_browseLimit] items would make that moment a lie for anyone whose
  /// library is bigger than one page, which for a service like this one is
  /// most people.
  ///
  /// Stops early on the first failure, same as a single [_syncLiked] call
  /// would — [hasMoreLikedSongs] stays true and [likedSongsSyncFailure]
  /// carries the reason, so `Load more` picks up from exactly where this
  /// left off rather than restarting.
  Future<void> _syncLikedToCompletion(String pluginId) async {
    await _syncLiked(pluginId, more: false);
    var pages = 0;
    while (hasMoreLikedSongs(pluginId) &&
        likedSongsSyncFailure(pluginId) == null &&
        ++pages < _maxLikedSyncPages) {
      await _syncLiked(
        pluginId,
        more: true,
        reloadLibrary: pages % _likedSyncReloadEveryPages == 0,
      );
    }
    // Whatever the loop's last page skipped — including the page that ended
    // it, on success or on failure — has to land before this returns, or the
    // library would sit behind the database until something unrelated
    // happened to reload it next.
    await _library.reloadAsync();
    notifyListeners();
  }

  Future<void> _syncLiked(
    String pluginId, {
    required bool more,
    bool reloadLibrary = true,
  }) async {
    final entry = _entryFor(pluginId);
    if (entry == null) return;

    final providers = entry.context.registeredLibraryProviders;
    final state = _likedSync.putIfAbsent(pluginId, _LikedSync.new);
    if (state.loading) return;
    if (more ? !state.hasMore : state.asked) return;
    if (providers.isEmpty) {
      state.asked = true;
      return;
    }

    state
      ..loading = true
      ..asked = true
      ..failure = null;
    // See the matching comment in `_browse`: `syncLikedSongs` is called from
    // `LibraryDetailScreen.initState` (right after `browse`, in fact), so a
    // synchronous `notifyListeners` here hits the same "during build" crash.
    scheduleMicrotask(notifyListeners);

    final cancel = _Deadline();
    final found = <({SwayveTrack track, String pluginId})>[];
    PluginFailure? failure;

    try {
      // The first provider that registered wins, mirroring every other
      // one-provider-per-plugin assumption already made for albums and
      // artist activity — a plugin registering more than one is unusual but
      // permitted, and there is nothing to disambiguate by if it does.
      final page = await providers.first
          .likedTracks(
            SwayveBrowseRequest(
              limit: _browseLimit,
              cursor: more ? state.cursor : null,
            ),
            cancel: cancel,
          )
          .timeout(SwayveTimeouts.operation);
      for (final track in page.items) {
        found.add((track: track, pluginId: pluginId));
      }
      state.cursor = page.cursor;
    } catch (error) {
      // The host's own deadline, applied regardless of what the plugin did
      // with the token — the same contract every other loader in this class
      // works to.
      cancel.cancel();
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'liked songs',
        ),
      );
      // Not retried here beyond what [_describe]'s copy already invites: a
      // sync that failed because the session itself went bad is expected to
      // show up as its own `SwayveAuthState` transition on the plugin's
      // `authStateChanges` stream, which [_watchAuth] is already listening to
      // — see [likedSongsSyncFailure]'s doc comment for how the two combine.
    }

    state
      ..loading = false
      ..failure = failure
      // Cleared on failure so the next sign-in (or manual retry) tries
      // again, matching [_browse] and [_loadArtistActivity].
      ..asked = failure == null;

    if (found.isNotEmpty) {
      // The write always lands; only the (expensive) full-library reload is
      // conditional. [_file] would otherwise do that reload itself,
      // synchronously — done here instead, so it can go through
      // [LibraryStore.reloadAsync] and run the table read off this isolate.
      final ids = _file(found, reloadLibrary: false);
      state.trackIds = more ? [...state.trackIds, ...ids] : ids;
      if (reloadLibrary) await _library.reloadAsync();
      notifyListeners();
      unawaited(_fillArtwork(found));
    } else {
      notifyListeners();
    }
  }

  /// The running plugin with this id, or null when it is not one.
  ({InstalledPlugin plugin, PluginHostContext context})? _entryFor(String id) {
    for (final entry in _plugins.active) {
      if (entry.plugin.id == id) return entry;
    }
    return null;
  }

  // ----------------------------------------------------------------- radio

  /// Whether anything running can start a station at all.
  ///
  /// The declared-capability question, not the per-track one. A row still has
  /// to say [Track.canSeedRadio] before the affordance is offered on it — see
  /// that field for why the two are separate — but there is no point asking a
  /// row anything when nothing in the app could act on the answer.
  bool get canStartRadio => _plugins.active.any(
    (entry) => entry.context.registeredRadioProviders.isNotEmpty,
  );

  /// Starts a station seeded by [seed].
  ///
  /// Asked of every running plugin that registered a [SwayveRadioProvider],
  /// concurrently, and the first one that claims the seed wins. Nothing here
  /// looks at which plugin published [seed]: an id another plugin minted is
  /// opaque, a provider that does not recognise one answers `null` rather
  /// than throwing — the SDK says so — and that null *is* the routing. Adding
  /// an "only ask the owner" shortcut would be this class deciding on a
  /// provider's behalf which seeds it can build a station from, which is
  /// exactly the knowledge it does not have.
  ///
  /// [context] is what the seed was a row of — the album, playlist or artist
  /// somebody was listening in — passed through untouched for a provider that
  /// wants to steer the station with it. Null is ordinary and providers are
  /// required to work without it.
  ///
  /// Failures are per plugin and never sink the call: one service being down
  /// leaves the others free to answer, exactly as [search] does.
  Future<PluginRadioOutcome> startRadio(Track seed, {String? context}) {
    final mediaId = seed.mediaId;
    final id = mediaId == null ? null : SwayveMediaId.tryParse(mediaId);
    if (id == null) return Future.value(PluginRadioOutcome.empty);
    return startRadioFrom(
      id,
      context: context == null ? null : SwayveMediaId.tryParse(context),
    );
  }

  /// Starts a station seeded by a media id rather than by a row.
  ///
  /// The same call as [startRadio] with the track step taken out, and it
  /// exists because not every seed is a song somebody is listening to. An
  /// artist page's "Radio" is seeded by `SwayveArtist.startRadio` — a station
  /// the service itself named on that artist's own page — and there is no
  /// [Track] anywhere in that gesture to carry it: the id came off a browse
  /// response, not out of the library, and minting a row for it so that this
  /// method could take one would be inventing a song that does not exist.
  ///
  /// [startRadio] is kept as the row-shaped door because every other caller in
  /// the app has a row in hand, and making them all unwrap a media id first
  /// would push this class's own id handling out into the player.
  Future<PluginRadioOutcome> startRadioFrom(
    SwayveMediaId seed, {
    SwayveMediaId? context,
  }) async {
    final id = seed;
    final seededIn = context;

    final sources = _plugins.active
        .where((e) => e.context.registeredRadioProviders.isNotEmpty)
        .toList();
    if (sources.isEmpty) return PluginRadioOutcome.empty;

    final answers = await Future.wait([
      for (final entry in sources) _startRadioOne(entry, id, seededIn),
    ]);

    final failures = <PluginFailure>[];
    PluginRadio? started;
    for (final answer in answers) {
      if (answer.failure != null) {
        failures.add(answer.failure!);
        continue;
      }
      // First claim wins, and the loop still runs to the end so that a plugin
      // which failed *after* the winner is still reported. A station that
      // started is not a reason to hide that another source is broken.
      started ??= answer.radio;
    }
    return PluginRadioOutcome(radio: started, failures: failures);
  }

  Future<_RadioAnswer> _startRadioOne(
    ({InstalledPlugin plugin, PluginHostContext context}) entry,
    SwayveMediaId seed,
    SwayveMediaId? seededIn,
  ) async {
    final cancel = _Deadline();
    try {
      for (final provider in entry.context.registeredRadioProviders) {
        final radio = await provider
            .startRadio(seed, context: seededIn, cancel: cancel)
            .timeout(SwayveTimeouts.operation);
        if (radio != null) {
          return _RadioAnswer(
            radio: PluginRadio(
              pluginId: entry.plugin.id,
              pluginName: entry.plugin.name,
              radio: radio,
            ),
          );
        }
      }
      return const _RadioAnswer();
    } on SwayvePluginUnsupportedException {
      // "I cannot do this at all", from a plugin that registered the provider
      // anyway. Not a failure worth putting on screen — it is the same answer
      // as not having registered one, arriving a round trip later.
      cancel.cancel();
      return const _RadioAnswer();
    } catch (error) {
      cancel.cancel();
      return _RadioAnswer(
        failure: PluginFailure(
          pluginId: entry.plugin.id,
          pluginName: entry.plugin.name,
          message: _describe(
            error,
            entry.plugin.name,
            pluginId: entry.plugin.id,
            operation: 'radio',
          ),
        ),
      );
    }
  }

  /// The next page of [radio], filed into the library.
  ///
  /// [cursor] is where the last page left off, and null asks for the first.
  ///
  /// ## The one thing worth getting right here
  ///
  /// A radio is endless by definition, so there is exactly one way a provider
  /// can say it has run out: an empty page **with a null cursor**. An empty
  /// page that still carries a cursor means "my upstream pages oddly, ask
  /// again" — which happens for real, and routinely, when a service returns a
  /// page whose every row turns out to be something this app cannot play and
  /// the provider filters them all out. Reading that as the end of the
  /// station is how radio appears to stop at random, so
  /// [PluginRadioPage.hasMore] is defined by the cursor alone and never by
  /// whether anything arrived.
  Future<PluginRadioPage> radioTracks(
    PluginRadio radio, {
    String? cursor,
  }) async {
    final entry = _entryFor(radio.pluginId);
    if (entry == null) return PluginRadioPage.ended;
    final providers = entry.context.registeredRadioProviders;
    if (providers.isEmpty) return PluginRadioPage.ended;

    final cancel = _Deadline();
    try {
      final page = await providers.first
          .radioTracks(
            radio.radio,
            SwayveBrowseRequest(limit: _browseLimit, cursor: cursor),
            cancel: cancel,
          )
          .timeout(SwayveTimeouts.operation);

      final found = [
        for (final track in page.items)
          (track: track, pluginId: entry.plugin.id),
      ];
      final ids = found.isEmpty ? const <String>[] : _file(found);
      if (found.isNotEmpty) {
        notifyListeners();
        unawaited(_fillArtwork(found));
      }
      return PluginRadioPage(trackIds: ids, cursor: page.cursor);
    } catch (error) {
      cancel.cancel();
      // A page that failed keeps the cursor it was asked with, so a retry asks
      // for the same page rather than skipping it — the same contract the
      // search and browse cursors work to. A null cursor here would end the
      // station over one bad round trip.
      return PluginRadioPage(
        cursor: cursor,
        failure: PluginFailure(
          pluginId: entry.plugin.id,
          pluginName: entry.plugin.name,
          message: _describe(
            error,
            entry.plugin.name,
            pluginId: entry.plugin.id,
            operation: 'radio page',
          ),
        ),
      );
    }
  }

  /// Tracks related to [track], most related first, filed into the library.
  ///
  /// Not a station and deliberately not paged: this is the "more like this"
  /// shelf, a finite answer given in one call. Asked of every plugin that
  /// registered a [SwayveRadioProvider], for the reason [startRadio] gives.
  Future<PluginSearchOutcome> related(Track track) async {
    final mediaId = track.mediaId;
    final id = mediaId == null ? null : SwayveMediaId.tryParse(mediaId);
    if (id == null) return PluginSearchOutcome.empty;

    final sources = _plugins.active
        .where((e) => e.context.registeredRadioProviders.isNotEmpty)
        .toList();
    if (sources.isEmpty) return PluginSearchOutcome.empty;

    final answers = await Future.wait([
      for (final entry in sources) _relatedOne(entry, id),
    ]);

    final failures = <PluginFailure>[];
    final found = <({SwayveTrack track, String pluginId})>[];
    var partial = false;
    for (final answer in answers) {
      if (answer.failure != null) {
        failures.add(answer.failure!);
        partial = true;
        continue;
      }
      for (final item in answer.tracks) {
        found.add((track: item, pluginId: answer.pluginId));
      }
    }

    final ids = _file(found);
    notifyListeners();
    unawaited(_fillArtwork(found));
    return PluginSearchOutcome(
      trackIds: ids,
      failures: failures,
      partial: partial,
    );
  }

  Future<_PluginAnswer> _relatedOne(
    ({InstalledPlugin plugin, PluginHostContext context}) entry,
    SwayveMediaId id,
  ) async {
    final cancel = _Deadline();
    try {
      final tracks = <SwayveTrack>[];
      for (final provider in entry.context.registeredRadioProviders) {
        tracks.addAll(
          await provider
              .related(id, cancel: cancel)
              .timeout(SwayveTimeouts.operation),
        );
      }
      return _PluginAnswer(
        pluginId: entry.plugin.id,
        tracks: tracks,
        cursors: const [],
        partial: false,
      );
    } on SwayvePluginUnsupportedException {
      return _PluginAnswer(
        pluginId: entry.plugin.id,
        tracks: const [],
        cursors: const [],
        partial: false,
      );
    } catch (error) {
      cancel.cancel();
      return _PluginAnswer.failed(
        pluginId: entry.plugin.id,
        failure: PluginFailure(
          pluginId: entry.plugin.id,
          pluginName: entry.plugin.name,
          message: _describe(
            error,
            entry.plugin.name,
            pluginId: entry.plugin.id,
            operation: 'related',
          ),
        ),
      );
    }
  }

  // ------------------------------------------------------------- playlists

  /// Every running plugin that publishes playlists, by id.
  ///
  /// The runtime fact rather than the declared one, exactly as [canBrowse]
  /// and `_abilityOf` read it: a manifest can claim `playlist_read` and
  /// register nothing, and what predicts the answer to asking is whether a
  /// provider is actually there.
  List<String> get playlistPluginIds => [
    for (final entry in _plugins.active)
      if (entry.context.registeredPlaylistProviders.isNotEmpty) entry.plugin.id,
  ];

  /// What [pluginId] has published so far. Empty until [loadPlaylists] has
  /// answered, and for a plugin with no playlists to publish.
  List<SwayvePlaylist> playlistsFor(String pluginId) =>
      _playlists[pluginId]?.items ?? const [];

  /// Whether a page of [pluginId]'s playlists is being fetched right now.
  bool isLoadingPlaylists(String pluginId) =>
      _playlists[pluginId]?.loading ?? false;

  /// Whether [pluginId] has another page of playlists to give.
  bool hasMorePlaylists(String pluginId) =>
      _playlists[pluginId]?.hasMore ?? false;

  /// Why [pluginId]'s playlists could not be read, when they could not be.
  PluginFailure? playlistsFailure(String pluginId) =>
      _playlists[pluginId]?.failure;

  /// Whether [pluginId] answered "sign in first" rather than failing.
  ///
  /// Its own question rather than a shape of [playlistsFailure], because the
  /// two want different things on screen: one is a sentence and a Try again
  /// button, the other is a sign-in prompt. Only a *personal* listing throws
  /// this — a service's own curated playlists are public and answer perfectly
  /// well signed out, which is why nothing in this surface waits to be signed
  /// in before it will ask.
  bool playlistsNeedAuth(String pluginId) =>
      _playlists[pluginId]?.needsAuth ?? false;

  /// Fills [pluginId]'s playlist shelf, if it has not already this session.
  ///
  /// Idempotent per session and clearing its own mark on failure, the same
  /// contract [browse] works to and for the same reasons.
  Future<void> loadPlaylists(String pluginId) =>
      _loadPlaylists(pluginId, more: false);

  /// Takes the next page of [pluginId]'s playlists.
  Future<void> loadMorePlaylists(String pluginId) =>
      _loadPlaylists(pluginId, more: true);

  Future<void> _loadPlaylists(String pluginId, {required bool more}) async {
    final entry = _entryFor(pluginId);
    if (entry == null) return;

    final providers = entry.context.registeredPlaylistProviders;
    final state = _playlists.putIfAbsent(pluginId, _PlaylistShelf.new);
    if (state.loading) return;
    if (more ? !state.hasMore : state.asked) return;
    if (providers.isEmpty) {
      state.asked = true;
      return;
    }

    state
      ..loading = true
      ..asked = true
      ..failure = null
      ..needsAuth = false;
    // Deferred for the reason spelled out in `_browse`: this is called from a
    // screen's `initState`, and a synchronous notification there throws.
    scheduleMicrotask(notifyListeners);

    final cancel = _Deadline();
    final fetched = <SwayvePlaylist>[];
    PluginFailure? failure;
    var needsAuth = false;
    String? next;

    try {
      final page = await providers.first
          .playlists(
            SwayveBrowseRequest(
              limit: _browseLimit,
              cursor: more ? state.cursor : null,
            ),
            cancel: cancel,
          )
          .timeout(SwayveTimeouts.operation);
      fetched.addAll(page.items);
      next = page.cursor;
    } on SwayvePluginAuthRequiredException catch (error) {
      // The one failure this surface handles rather than merely reports. A
      // provider whose playlist listing is the signed-in user's own says so
      // here, and the screen offers a sign-in instead of an error.
      cancel.cancel();
      needsAuth = true;
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'playlists',
        ),
      );
    } catch (error) {
      cancel.cancel();
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'playlists',
        ),
      );
    }

    state
      ..loading = false
      ..failure = failure
      ..needsAuth = needsAuth
      ..asked = failure == null
      ..cursor = failure == null ? next : state.cursor;
    if (fetched.isNotEmpty) {
      state.items = more ? [...state.items, ...fetched] : fetched;
    }
    notifyListeners();
  }

  /// The ids of the tracks in [playlistMediaId], in playlist order, once
  /// [openPlaylist] has answered.
  List<String> playlistTrackIds(String playlistMediaId) =>
      _playlistTracks[playlistMediaId]?.trackIds ?? const [];

  /// Whether [playlistMediaId]'s listing is being fetched right now.
  bool isOpeningPlaylist(String playlistMediaId) =>
      _playlistTracks[playlistMediaId]?.loading ?? false;

  /// Whether [playlistMediaId] has another page of tracks to give.
  bool hasMorePlaylistTracks(String playlistMediaId) =>
      _playlistTracks[playlistMediaId]?.hasMore ?? false;

  /// Why [playlistMediaId] could not be read, when it could not be.
  PluginFailure? playlistTracksFailure(String playlistMediaId) =>
      _playlistTracks[playlistMediaId]?.failure;

  /// Whether [playlistMediaId] answered "sign in first". See
  /// [playlistsNeedAuth].
  bool playlistTracksNeedAuth(String playlistMediaId) =>
      _playlistTracks[playlistMediaId]?.needsAuth ?? false;

  /// Fetches a playlist's tracks from the plugin that published it.
  Future<void> openPlaylist(String playlistMediaId) =>
      _loadPlaylistTracks(playlistMediaId, more: false);

  /// Takes the next page of [playlistMediaId]'s tracks.
  Future<void> loadMorePlaylistTracks(String playlistMediaId) =>
      _loadPlaylistTracks(playlistMediaId, more: true);

  Future<void> _loadPlaylistTracks(
    String playlistMediaId, {
    required bool more,
  }) async {
    final id = SwayveMediaId.tryParse(playlistMediaId);
    if (id == null) return;
    final entry = _entryFor(id.pluginId);
    if (entry == null) return;

    final providers = entry.context.registeredPlaylistProviders;
    final state = _playlistTracks.putIfAbsent(
      playlistMediaId,
      _PlaylistTracks.new,
    );
    if (state.loading) return;
    if (more ? !state.hasMore : state.asked) return;
    if (providers.isEmpty) {
      state.asked = true;
      return;
    }

    state
      ..loading = true
      ..asked = true
      ..failure = null
      ..needsAuth = false;
    scheduleMicrotask(notifyListeners);

    final cancel = _Deadline();
    final found = <({SwayveTrack track, String pluginId})>[];
    PluginFailure? failure;
    var needsAuth = false;
    String? next;

    try {
      final page = await providers.first
          .playlistTracks(
            id,
            SwayveBrowseRequest(
              limit: _browseLimit,
              cursor: more ? state.cursor : null,
            ),
            cancel: cancel,
          )
          .timeout(SwayveTimeouts.operation);
      for (final track in page.items) {
        found.add((track: track, pluginId: entry.plugin.id));
      }
      next = page.cursor;
    } on SwayvePluginAuthRequiredException catch (error) {
      cancel.cancel();
      needsAuth = true;
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'playlist',
        ),
      );
    } catch (error) {
      cancel.cancel();
      failure = PluginFailure(
        pluginId: entry.plugin.id,
        pluginName: entry.plugin.name,
        message: _describe(
          error,
          entry.plugin.name,
          pluginId: entry.plugin.id,
          operation: 'playlist',
        ),
      );
    }

    state
      ..loading = false
      ..failure = failure
      ..needsAuth = needsAuth
      ..asked = failure == null
      ..cursor = failure == null ? next : state.cursor;

    if (found.isNotEmpty) {
      final ids = _file(found);
      state.trackIds = more ? [...state.trackIds, ...ids] : ids;
    }
    notifyListeners();
    if (found.isNotEmpty) unawaited(_fillArtwork(found));
  }

  // ---------------------------------------------------------------- lyrics

  /// Whether anything running can answer for a lyric.
  bool get canFetchLyrics => _plugins.active.any(
    (entry) => entry.context.registeredLyricsProviders.isNotEmpty,
  );

  /// The best lyric any running plugin has for [track], or null when none
  /// has one.
  ///
  /// Asked of **every** plugin declaring `lyrics`, not only the one that
  /// published the song, and that is the capability's design rather than a
  /// convenience here: the SDK widened this call to take a whole
  /// [SwayveTrack] precisely because a lyrics service holds no music and a
  /// media id another plugin minted means nothing to it. What it can work
  /// from is the recording, so that is what it is handed — see
  /// [trackToPluginTrack].
  ///
  /// The answers are ranked rather than raced. First-to-answer is the wrong
  /// rule here for the same reason it is wrong anywhere the answers differ in
  /// kind: a plain lyric that arrived in 40ms is not better than a word-timed
  /// one that took 400. See `lyrics_quality.dart`, which is the one place
  /// that ordering is written down, and which is also what `LyricsService`
  /// ranks LRCLIB against these with.
  Future<PluginLyrics?> lyricsFor(Track track) async {
    final sources = _plugins.active
        .where((e) => e.context.registeredLyricsProviders.isNotEmpty)
        .toList();
    if (sources.isEmpty) return null;

    final answers = await Future.wait([
      for (final entry in sources) _lyricsFromOne(entry, track),
    ]);

    PluginLyrics? best;
    for (final answer in answers) {
      if (answer == null) continue;
      // Strictly better, never merely equal — so a tie leaves the earlier
      // provider's answer standing rather than the last one iterated.
      if (best == null || lyricsBeat(answer.lyrics, best.lyrics)) {
        best = answer;
      }
    }
    return best;
  }

  Future<PluginLyrics?> _lyricsFromOne(
    ({InstalledPlugin plugin, PluginHostContext context}) entry,
    Track track,
  ) async {
    final described = trackToPluginTrack(track, localPluginId: entry.plugin.id);
    final cancel = _Deadline();
    try {
      PluginLyrics? best;
      for (final provider in entry.context.registeredLyricsProviders) {
        final lyrics = await provider
            .lyrics(described, cancel: cancel)
            .timeout(SwayveTimeouts.operation);
        if (lyrics == null) continue;
        final candidate = PluginLyrics(
          pluginId: entry.plugin.id,
          pluginName: entry.plugin.name,
          lyrics: lyrics,
        );
        if (best == null || lyricsBeat(lyrics, best.lyrics)) best = candidate;
      }
      return best;
    } catch (error) {
      cancel.cancel();
      // Logged and dropped rather than reported. A lyric is decoration on a
      // screen whose job is to play a song, and there is always another
      // source — the built-in ones included — with its own answer to give.
      _describe(
        error,
        entry.plugin.name,
        pluginId: entry.plugin.id,
        operation: 'lyrics',
      );
      return null;
    }
  }

  // --------------------------------------------------------------- visuals

  /// Whether anything running can put a moving picture behind a song.
  bool get canFetchVisuals => _plugins.active.any(
    (entry) => entry.context.registeredVisualsProviders.isNotEmpty,
  );

  /// A visual to play behind [track], or null when nothing has one.
  ///
  /// Asked of every plugin declaring `visuals`, for exactly the reason
  /// [lyricsFor] is: the service holding a music video is very often not the
  /// service the audio is coming from, so the provider is handed the
  /// recording rather than an id it could not read.
  ///
  /// First non-null wins. Unlike a lyric there is nothing to rank — a video
  /// and a motion cover are different kinds of thing rather than better and
  /// worse versions of one, and the SDK already asks a provider to answer
  /// null rather than offer a near miss.
  ///
  /// Cached for the session under the same staleness idiom [resolve] uses,
  /// and for the same reason: a visual is a media address the now-playing
  /// screen will ask for again every time somebody opens it.
  Future<SwayveVisual?> visualFor(Track track) async {
    final key = track.mediaId ?? track.id;
    final cached = _visuals[key];
    if (cached != null && !cached.isStale) return cached.visual;

    final sources = _plugins.active
        .where((e) => e.context.registeredVisualsProviders.isNotEmpty)
        .toList();
    if (sources.isEmpty) return null;

    final answers = await Future.wait([
      for (final entry in sources) _visualFromOne(entry, track),
    ]);
    for (final answer in answers) {
      final visual = answer.visual;
      if (visual == null) continue;
      _logVisual(track, visual: visual, answers: answers);
      _visuals[key] = _CachedVisual(visual);
      return visual;
    }
    // The negative answer is cached too, and on purpose: most recordings have
    // no video anywhere, and without this every visit to the now-playing
    // screen would ask every visuals plugin about the same song again.
    //
    // A *failure* is not a negative answer, though, and treating the two
    // alike is why configuring a visuals plugin used to need an app restart
    // to take effect: the first lookup ran before there were any credentials,
    // threw, and left behind a cached null that outlived the fix. Only an
    // answer a provider actually gave is worth remembering — a plugin that
    // threw has told us nothing about this track.
    if (answers.every((answer) => !answer.failed)) {
      _visuals[key] = _CachedVisual(null);
    }
    _logVisual(track, visual: null, answers: answers);
    return null;
  }

  /// One line per song per session, recording what the visuals plugins
  /// actually answered.
  ///
  /// Written from the two exits of [visualFor] and never from the cache hit
  /// above them, so this is a record of resolutions rather than of asks — the
  /// now-playing screen and the desktop panel both ask about the same track,
  /// and a log that counted asks would say the work happened twice.
  ///
  /// The failure count is the whole reason a negative answer is worth logging
  /// at all: "nobody has a canvas for this song" and "the one plugin that
  /// might have is misconfigured" look identical on screen, and this is the
  /// only place they are told apart. The address is never logged — a canvas
  /// URL is signed, and `_describe` already carries anything that went wrong.
  void _logVisual(
    Track track, {
    required SwayveVisual? visual,
    required List<({SwayveVisual? visual, bool failed})> answers,
  }) => Log.debug(
    LogSubsystem.plugin,
    visual == null ? 'No visual for this track' : 'Visual resolved',
    data: {
      'title': track.title,
      if (visual != null) 'kind': visual.kind.name,
      if (visual != null) 'source': visual.source,
      'failed': answers.where((answer) => answer.failed).length,
    },
  );

  /// One plugin's answer, and whether it managed to give one at all.
  ///
  /// The two null cases have to stay distinguishable all the way back up to
  /// [visualFor]'s cache — see the comment there.
  Future<({SwayveVisual? visual, bool failed})> _visualFromOne(
    ({InstalledPlugin plugin, PluginHostContext context}) entry,
    Track track,
  ) async {
    final described = trackToPluginTrack(track, localPluginId: entry.plugin.id);
    final cancel = _Deadline();
    try {
      for (final provider in entry.context.registeredVisualsProviders) {
        final visual = await provider
            .visual(described, cancel: cancel)
            .timeout(SwayveTimeouts.operation);
        if (visual != null) return (visual: visual, failed: false);
      }
      return (visual: null, failed: false);
    } catch (error) {
      cancel.cancel();
      _describe(
        error,
        entry.plugin.name,
        pluginId: entry.plugin.id,
        operation: 'visual',
      );
      return (visual: null, failed: true);
    }
  }

  /// What each plugin has published as a playlist shelf, by plugin id.
  final Map<String, _PlaylistShelf> _playlists = {};

  /// How far through one playlist's tracks this session has read, keyed by the
  /// playlist's own media id.
  final Map<String, _PlaylistTracks> _playlistTracks = {};

  /// The last visual answered for a media id, and when it goes stale.
  final Map<String, _CachedVisual> _visuals = {};

  // -------------------------------------------------------------- playback

  /// Resolves [track] to something that can be played.
  ///
  /// [video] chooses which of the two answers a plugin may hold. Audio asks
  /// for `preferAudioOnly` and forbids an embed, so a provider that only has a
  /// page to render says `SwayvePluginUnsupportedException` rather than
  /// handing back something the audio engine cannot decode; video asks for the
  /// opposite. That pair of hints is precisely what `SwayvePlaybackHints` was
  /// designed to express, and it is what lets one provider serve both the
  /// record and the music-video view without the host knowing which service is
  /// behind either.
  ///
  /// Throws the SDK's own exceptions, unchanged. The caller is the player, and
  /// the player already has to tell "cannot play this at all" apart from
  /// "could not reach it right now" — which is the distinction those types
  /// carry.
  Future<SwayvePlayableSource> resolve(
    Track track, {
    required bool video,
  }) async {
    final plugin = pluginFor(track);
    final mediaId = track.mediaId;
    if (plugin == null || mediaId == null) {
      throw SwayvePluginUnavailableException(
        'The plugin that holds "${track.title}" is not running.',
      );
    }

    final cacheKey = '$mediaId#${video ? 'video' : 'audio'}';
    final cached = _sources[cacheKey];
    if (cached != null && !cached.isStale) return cached.source;

    final context = _plugins.contextFor(plugin.id);
    final providers = context?.registeredStreamProviders ?? const [];
    if (providers.isEmpty) {
      throw SwayvePluginUnsupportedException(
        '${plugin.name} does not play anything.',
      );
    }

    final id = SwayveMediaId.parse(mediaId);
    final hints = SwayvePlaybackHints(
      preferAudioOnly: !video,
      allowWebEmbed: video,
    );

    final cancel = _Deadline();
    SwayvePluginException? lastRefusal;
    for (final provider in providers) {
      try {
        final source = await provider
            .resolvePlayback(id, hints: hints, cancel: cancel)
            .timeout(SwayveTimeouts.operation);
        _sources[cacheKey] = _CachedSource(source);
        return source;
      } on SwayvePluginUnsupportedException catch (error) {
        // This provider cannot serve this item under these hints. Another one
        // registered by the same plugin might, so keep the refusal and try the
        // next rather than treating the first no as the plugin's answer.
        lastRefusal = error;
      } on TimeoutException {
        cancel.cancel();
        throw SwayvePluginTimeoutException(
          '${plugin.name} took too long to start "${track.title}".',
          limit: SwayveTimeouts.operation,
        );
      }
    }

    throw lastRefusal ??
        SwayvePluginUnsupportedException(
          '${plugin.name} cannot play "${track.title}".',
        );
  }

  /// Drops any cached source for [track], so the next resolve asks again.
  ///
  /// Called when playback of a plugin track fails: the likeliest cause is a
  /// URL that expired earlier than the plugin claimed, and retrying the same
  /// dead one is the one thing guaranteed not to help.
  void invalidate(Track track) {
    final mediaId = track.mediaId;
    if (mediaId == null) return;
    _sources
      ..remove('$mediaId#audio')
      ..remove('$mediaId#video');
  }

  // ----------------------------------------------------------------- teardown

  /// Forgets what a plugin put in the library, except what is already yours.
  ///
  /// A disabled plugin cannot resolve a source, so a song it supplied and
  /// nothing fetched is a row that does nothing when tapped — worse than being
  /// gone, because there is nothing on screen to explain it. Those go, and the
  /// cached covers with them.
  ///
  /// **Songs that were downloaded stay.** A downloaded plugin track is a file
  /// on this phone that plays with everything in the world switched off, which
  /// is the promise the whole product is built around — and deleting somebody's
  /// music because they turned a setting off is the one thing this app goes
  /// out of its way never to do. The row keeps its media id, so switching the
  /// plugin back on makes it streamable and downloadable again without a
  /// single byte moving. Freeing the space is offered where every other
  /// download is: through `removeDownloads`, with the figure stated first.
  ///
  /// This applies to deleting a plugin as well as to disabling one. [deleted]
  /// is not consulted, and that is deliberate rather than an oversight: the
  /// difference between the two is whether the *plugin* is still installed,
  /// and neither is a statement about music somebody chose to keep.
  ///
  /// Likes survive either way. `track_likes` is keyed by content hash, the
  /// hash for a plugin item is derived from its media id, and switching the
  /// plugin back on mints the same hashes again — so somebody who turns a
  /// service off for a week gets their hearts back with it.
  void _forget(String pluginId, {required bool deleted}) {
    // Before the early return below, because a plugin switched off and back on
    // has to fetch its catalogue again — the rows it left behind are the
    // downloaded ones, and they are not the shelf.
    _browses.remove(pluginId);
    _albums.removeWhere(
      (albumId, _) => SwayveMediaId.tryParse(albumId)?.pluginId == pluginId,
    );
    _artists.removeWhere(
      (artistId, _) => SwayveMediaId.tryParse(artistId)?.pluginId == pluginId,
    );

    final origin = Track.originForPlugin(pluginId);
    final rows = _db.tracksFromOrigin(origin);
    if (rows.isEmpty) return;

    final dropped = <String>[];
    for (final row in rows) {
      _sources
        ..remove('${row.mediaId}#audio')
        ..remove('${row.mediaId}#video');
      if (row.isPlayableOffline) continue;
      dropped.add(row.id);
      _deleteQuietly(row.artworkPath);
    }

    if (dropped.isNotEmpty) _db.deleteTracks(dropped);
    _library.reload();
    _librariesChanged();
  }

  void _deleteQuietly(String? path) {
    if (path == null) return;
    try {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    } catch (_) {
      // A file that will not delete is a few megabytes on a phone, and the
      // storage screen can still account for it. Failing a plugin removal over
      // it would leave the library half torn down instead.
    }
  }

  /// Whatever went wrong, as one sentence somebody can read — and the same
  /// failure, in full, in the log.
  ///
  /// ## Why the plugin's own words are not used
  ///
  /// `SwayvePluginException.message` is written by whoever wrote the plugin,
  /// for whoever debugs it. The SDK says so in as many words: *"this is not a
  /// user-facing string: the host is responsible for turning a failure into
  /// user-readable copy"*. Passing it through put developer prose on the
  /// Explore search note and, at hero scale, across a whole library page —
  /// `SwayveAlbum.releaseDate: expected an ISO-8601 date but got '0000-00-00'`
  /// is a true sentence and a useless one to somebody who wanted to hear a
  /// song. What the host switches on instead is [SwayvePluginException.code],
  /// which the SDK ships on every subtype precisely so that a host can write
  /// its own copy per failure kind and keep it stable across plugins.
  ///
  /// The unrecognised-code arm is deliberately the malformed-response
  /// sentence rather than a generic one. A code this host has never heard of
  /// means a plugin built against a newer SDK than this app, which from the
  /// reader's side is indistinguishable from a plugin talking nonsense: in
  /// both cases something arrived that Swayve could not read.
  ///
  /// Everything the plugin actually said goes to the log at the same moment,
  /// tagged with the plugin and the call that failed, so the sentence taken
  /// off the screen is still on the record.
  String _describe(
    Object error,
    String pluginName, {
    required String pluginId,
    required String operation,
  }) {
    final code = error is SwayvePluginException ? error.code : null;

    Log.warn(
      LogSubsystem.plugin,
      'Plugin call failed',
      data: {'plugin': pluginId, 'operation': operation, 'code': ?code},
      error: error,
    );

    return switch (code) {
      'plugin_unavailable' =>
        "$pluginName isn't answering right now. "
            'Try again in a moment.',
      'plugin_timeout' =>
        '$pluginName took too long to answer. '
            'Try again in a moment.',
      'plugin_cancelled' => '$pluginName was still looking when this stopped.',
      'plugin_auth_required' => 'Sign in to $pluginName to see what it has.',
      'plugin_rate_limited' =>
        '$pluginName is asking Swayve to slow down. '
            'Give it a minute and try again.',
      'plugin_unsupported' => "$pluginName doesn't offer this.",
      'permission_denied' => "$pluginName isn't allowed to do this.",
      'incompatible_api' => '$pluginName needs a newer version of Swayve.',
      // Both the SDK's own malformed-response code and anything this host has
      // not heard of. See the doc comment above.
      _ when code != null =>
        '$pluginName sent something Swayve could not read.',
      _ => switch (error) {
        TimeoutException() =>
          '$pluginName took too long to answer. '
              'Try again in a moment.',
        _ => '$pluginName could not be reached.',
      },
    };
  }

  @override
  void dispose() {
    _plugins
      ..onDeactivated = null
      ..removeListener(_librariesChanged);
    for (final subscription in _authWatches.values) {
      subscription.cancel();
    }
    _authWatches.clear();
    _http.close();
    super.dispose();
  }

  /// Called by the app lifecycle owner so backgrounded apps stop starting
  /// low-priority artwork work and resume it when foregrounded.
  void setArtworkPaused(bool paused) {
    _artworkPaused = paused;
    if (!paused) {
      _drainArtworkDownloads();
      _drainArtistLookups();
      _drainCanonicalEnhancements();
    }
  }
}

/// The filename a plugin item's cover is cached under.
///
/// The hash rather than the raw media id: an id is opaque and may contain
/// slashes, colons and anything else a provider felt like, none of which
/// belong in a path. The hash is hex and is already this song's identity
/// everywhere else in the app.
/// A short, filename-safe digest of an image address.
///
/// Short on purpose: it is a cache-busting suffix rather than an identity, so
/// it only has to change when the URL does. Eight hex characters is four
/// billion values against the handful of addresses one song will ever have.
String _fingerprint(Uri image) =>
    sha256.convert(utf8.encode(image.toString())).toString().substring(0, 8);

String pluginArtworkKey(String mediaIdUri) {
  final id = SwayveMediaId.tryParse(mediaIdUri);
  return id == null
      ? mediaIdUri.hashCode.toRadixString(16)
      : pluginTrackHash(id);
}

class _PluginAnswer {
  const _PluginAnswer({
    required this.pluginId,
    required this.tracks,
    required this.cursors,
    required this.partial,
  }) : failure = null;

  const _PluginAnswer.failed({required this.pluginId, required this.failure})
    : tracks = const [],
      cursors = const [],
      partial = true;

  final String pluginId;
  final List<SwayveTrack> tracks;

  /// Where each of this plugin's providers got to, index-aligned with the
  /// order it registered them, and null for one that has reached the end.
  final List<String?> cursors;

  final bool partial;
  final PluginFailure? failure;
}

/// How far through one plugin's catalogue this session has read.
class _Browse {
  /// Whether a page is in flight.
  bool loading = false;

  /// Whether a first page has been asked for and not since failed.
  bool asked = false;

  /// The continuation token for each of the plugin's catalogue providers, in
  /// the order it registered them, and null where that provider has reached
  /// its end.
  ///
  /// Per provider rather than one for the plugin, because the token is the
  /// provider's own and handing one provider's cursor to another is the one
  /// thing the SDK says the host must never do with an opaque string.
  List<String?> cursors = const [];

  /// The ordering the first page was taken with, reused for every page after
  /// it. See the fallback in `_browse` for why this is not always what was
  /// asked for.
  SwayveSortOrder? sort;

  /// Why the last page could not be read, when it could not be. Cleared at the
  /// start of every attempt.
  PluginFailure? failure;

  /// The plugin's own real new-releases feed, most recent first — the first
  /// page only, fetched once per session alongside the popular/trending page
  /// above. See the doc comment in `_browse`. Empty both before a first page
  /// has been asked for and when the plugin answered the question with
  /// nothing; the two look the same on purpose, since neither is something to
  /// keep asking about this session.
  List<String> newTrackIds = const [];

  /// The plugin's own real popular/trending feed (or its natural order, when
  /// it has no chart) — the first page only. `browseMore` continues the
  /// underlying pagination in [cursors]/[sort]; this list is not extended by
  /// it, since a discovery shelf is always a plugin's own front page, not
  /// something to page through.
  List<String> trendingTrackIds = const [];

  bool get hasMore => cursors.any((cursor) => cursor != null);
}

/// One artist's own page, as fetched this session.
///
/// Deliberately not [_Browse]: an artist lookup is a single call with no
/// cursor — the page a service publishes is the page, and there is no second
/// one to ask for — so the paging half of that class would sit unused, and the
/// answer here is an object rather than a list of track ids.
class _ArtistDetail {
  /// Whether the lookup is in flight.
  bool loading = false;

  /// Whether it has been asked and has not since failed.
  bool asked = false;

  /// What the plugin said, or null both before it has answered and when it
  /// answered that it does not know this artist.
  PluginArtist? artist;

  /// Why the artist could not be read, when they could not be. Cleared at the
  /// start of every attempt.
  PluginFailure? failure;
}

/// How far through one artist's public activity this session has read.
class _ArtistActivity {
  /// Whether a page is in flight.
  bool loading = false;

  /// Whether a first page has been asked for and not since failed.
  bool asked = false;

  /// The liked tracks fetched so far, best first.
  List<String> likedTrackIds = [];

  /// The reposted tracks fetched so far, best first.
  List<String> repostedTrackIds = [];

  /// The continuation token for the liked feed, and null once it has ended.
  String? likedCursor;

  /// The continuation token for the reposted feed, and null once it has
  /// ended.
  String? repostedCursor;

  /// Why the last page could not be read, when it could not be. Cleared at
  /// the start of every attempt.
  PluginFailure? failure;
}

/// How far one plugin's own liked-songs shelf has been synced this session.
///
/// Deliberately not [_Browse]: a plugin's liked songs are one feed with one
/// cursor, not the popular/new-releases pair a catalogue publishes, and
/// reusing the two-shelf shape here would leave half of it always unused.
class _LikedSync {
  /// Whether a page is in flight.
  bool loading = false;

  /// Whether a first page has been asked for and not since failed. Cleared by
  /// [PluginCatalog.resyncLikedSongs] on purpose — see its doc comment.
  bool asked = false;

  /// The continuation token, and null once the feed has ended.
  String? cursor;

  /// Why the last page could not be synced, when it could not be. Cleared at
  /// the start of every attempt.
  PluginFailure? failure;

  /// The ids of the tracks fetched so far, in the order the plugin gave
  /// them.
  List<String> trackIds = [];

  bool get hasMore => cursor != null;
}

/// An artist's own page as a plugin published it, ready to be drawn.
///
/// A wrapper around [SwayveArtist] rather than the SDK type handed straight to
/// the screen, and the two things it adds are the two things a screen cannot
/// work out for itself: which plugin answered — so a failure can be named
/// after the service rather than after "a plugin" — and where the pictures
/// ended up on this device. Everything else is forwarded untouched, because
/// the SDK model is already the shape the page wants.
@immutable
class PluginArtist {
  const PluginArtist({
    required this.pluginId,
    required this.pluginName,
    required this.artist,
    required this.shelves,
    this.imagePath,
    this.bannerPath,
  });

  /// Who answered.
  final String pluginId;

  /// And what they are called, for anything shown to a person.
  final String pluginName;

  /// The artist exactly as the provider described them — the counts, the
  /// biography, the play and radio ids.
  final SwayveArtist artist;

  /// The page's shelves, in the order the provider put them. See
  /// [PluginArtistShelf].
  final List<PluginArtistShelf> shelves;

  /// The artist's portrait on this device, once it has been downloaded.
  ///
  /// A path and not the address, because every image in this interface is
  /// drawn from a file — see `MusicArtwork` — and the poster header derives
  /// the page's whole colour scheme by reading one.
  final String? imagePath;

  /// Their banner on this device, on the same terms.
  final String? bannerPath;

  /// Returns a copy with the pictures filled in.
  PluginArtist copyWith({String? imagePath, String? bannerPath}) =>
      PluginArtist(
        pluginId: pluginId,
        pluginName: pluginName,
        artist: artist,
        shelves: shelves,
        imagePath: imagePath ?? this.imagePath,
        bannerPath: bannerPath ?? this.bannerPath,
      );
}

/// One shelf of an artist's page.
///
/// [SwayveArtistSection] with its tracks swapped for the library ids they were
/// filed under. That swap is the whole reason this type exists: a shelf of
/// songs has to be drawn by the same row widget, played by the same queue and
/// hearted by the same button as every other list in the app, and all three of
/// those take a [Track] off [LibraryStore]. The releases, artists and
/// playlists are passed through as the SDK's own types, because there is no
/// local table for any of them to be filed into.
@immutable
class PluginArtistShelf {
  const PluginArtistShelf({
    required this.kind,
    required this.trackIds,
    required this.albums,
    required this.artists,
    required this.playlists,
    this.title,
  });

  /// What this shelf is a shelf of. What a page lays out by — never [title],
  /// which is localized to whatever market the request was made from.
  final SwayveArtistSectionKind kind;

  /// The provider's own heading, when it had one.
  final String? title;

  /// The songs on this shelf, in provider order — which for a top-songs shelf
  /// is the ranking, and must not be re-sorted before it is drawn.
  final List<String> trackIds;

  /// The releases on this shelf, in provider order.
  final List<SwayveAlbum> albums;

  /// The artists on this shelf, in provider order.
  final List<SwayveArtist> artists;

  /// The playlists on this shelf, in provider order.
  final List<SwayvePlaylist> playlists;

  /// Whether the shelf holds nothing at all.
  bool get isEmpty =>
      trackIds.isEmpty &&
      albums.isEmpty &&
      artists.isEmpty &&
      playlists.isEmpty;
}

/// A station a plugin minted, and which plugin to keep asking.
///
/// The plugin id is carried beside the [SwayveRadio] rather than dug back out
/// of the station id, because the two are not required to agree: a provider
/// may mint a station id in whatever namespace it likes, and the only
/// guaranteed answer to "who do I hand this back to" is "whoever answered
/// `startRadio`".
class PluginRadio {
  const PluginRadio({
    required this.pluginId,
    required this.pluginName,
    required this.radio,
  });

  final String pluginId;

  /// The plugin's display name, for a queue heading that says where the music
  /// is coming from.
  final String pluginName;

  final SwayveRadio radio;

  /// What to call the station.
  ///
  /// The provider's own name for it when it gave one, and null otherwise —
  /// at which point the caller phrases it. That split is the SDK's: a host
  /// has the seed too and can name a station in the reader's own language,
  /// which a plugin cannot.
  String? get title => radio.title;
}

/// The result of asking every plugin to start a station.
class PluginRadioOutcome {
  const PluginRadioOutcome({this.radio, this.failures = const []});

  static const empty = PluginRadioOutcome();

  /// The station that started, or null when nothing could seed one. Null is
  /// an ordinary answer and not a failure — see [failures] for that.
  final PluginRadio? radio;

  /// The plugins that could not answer. Empty is the ordinary case, and a
  /// non-empty list alongside a non-null [radio] is perfectly possible.
  final List<PluginFailure> failures;
}

/// One page of a station.
class PluginRadioPage {
  const PluginRadioPage({this.trackIds = const [], this.cursor, this.failure});

  /// The station has run dry. The *only* way that is said — see
  /// [PluginCatalog.radioTracks].
  static const ended = PluginRadioPage();

  /// The ids of this page's tracks, in the order the provider gave them.
  final List<String> trackIds;

  /// Where to carry on from, and null once there is genuinely no more.
  final String? cursor;

  /// Why this page could not be read, when it could not be.
  final PluginFailure? failure;

  /// Whether to ask again.
  ///
  /// Defined by the cursor and by nothing else. An empty page carrying a
  /// cursor is a provider saying "my upstream pages oddly, ask again", which
  /// is a thing that really happens — a page whose every row was filtered out
  /// — and reading it as the end is how a station stops for no reason.
  bool get hasMore => cursor != null;
}

/// A lyric one plugin answered with, and who answered.
class PluginLyrics {
  const PluginLyrics({
    required this.pluginId,
    required this.pluginName,
    required this.lyrics,
  });

  final String pluginId;
  final String pluginName;

  /// Everything the provider published, unaltered — including
  /// [SwayveLyrics.words], which nothing draws yet and which is carried
  /// through rather than dropped so that the surface which will draw it does
  /// not have to re-fetch every lyric in the library to get it back.
  final SwayveLyrics lyrics;
}

/// What one plugin has published as playlists this session.
class _PlaylistShelf {
  bool loading = false;

  /// Whether a first page has been asked for and not since failed.
  bool asked = false;

  List<SwayvePlaylist> items = const [];

  /// The continuation token, and null once the shelf has ended.
  String? cursor;

  PluginFailure? failure;

  /// Whether the last attempt was refused for want of a session rather than
  /// having failed. See [PluginCatalog.playlistsNeedAuth].
  bool needsAuth = false;

  bool get hasMore => cursor != null;
}

/// How far through one playlist's tracks this session has read.
class _PlaylistTracks {
  bool loading = false;
  bool asked = false;
  List<String> trackIds = [];
  String? cursor;
  PluginFailure? failure;
  bool needsAuth = false;

  bool get hasMore => cursor != null;
}

/// One plugin's answer to `startRadio`, with the failure already described.
class _RadioAnswer {
  const _RadioAnswer({this.radio, this.failure});

  final PluginRadio? radio;
  final PluginFailure? failure;
}

/// A visual, and when to stop believing its address.
///
/// The same shape as [_CachedSource] below, and kept apart from it because the
/// two expire on different information: a `SwayvePlayableSource` states its
/// own lifetime and a [SwayveVisual] does not, so this has to pick one. Ten
/// minutes is long enough that opening and closing the now-playing screen
/// costs nothing, and short enough that a signed CDN address which typically
/// lives about an hour has not gone bad underneath it.
///
/// A null [visual] is a real cached answer — "nobody has a video for this" —
/// which is the common case and the one most worth not re-asking about.
class _CachedVisual {
  _CachedVisual(this.visual) : _until = DateTime.now().add(_ttl);

  static const _ttl = Duration(minutes: 10);

  final SwayveVisual? visual;
  final DateTime _until;

  bool get isStale => !DateTime.now().isBefore(_until);
}

class _CachedSource {
  _CachedSource(this.source)
    : expiresAt = source.expiresIn == null
          ? null
          // Re-resolved a little before the plugin says it has to be, so a
          // source does not go stale between being handed to the player and
          // the player getting round to opening it.
          : DateTime.now().add(source.expiresIn! - const Duration(seconds: 30));

  final SwayvePlayableSource source;
  final DateTime? expiresAt;

  bool get isStale {
    final at = expiresAt;
    return at != null && !DateTime.now().isBefore(at);
  }
}

/// The host's end of the cancellation contract.
///
/// The SDK ships a token source for tests; this is the production one, and it
/// is three lines because the contract is small — cancel once, never
/// un-cancel, complete the future exactly once and never with an error.
class _Deadline implements SwayveCancellationToken {
  final Completer<void> _completer = Completer<void>();

  @override
  bool get isCancelled => _completer.isCompleted;

  @override
  Future<void> get whenCancelled => _completer.future;

  @override
  void throwIfCancelled() {
    if (isCancelled) throw const SwayvePluginCancelledException();
  }

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

/// A queued enhancement has a future from the moment it is scheduled, but
/// does not start network work until the small enhancement window admits it.
class _CanonicalEnhancementJob {
  _CanonicalEnhancementJob(this._work);

  final Future<void> Function() _work;
  final Completer<void> _completion = Completer<void>();

  Future<void> get future => _completion.future;

  Future<void> run() async {
    try {
      await _work();
      _completion.complete();
    } catch (error, stack) {
      _completion.completeError(error, stack);
    }
  }
}

class _ArtworkDownloadJob {
  _ArtworkDownloadJob(this._work, {required this.background});

  final Future<String?> Function() _work;
  final bool background;
  final Completer<String?> _completion = Completer<String?>();

  Future<String?> get future => _completion.future;

  Future<void> run() async {
    try {
      _completion.complete(await _work());
    } catch (error, stack) {
      _completion.completeError(error, stack);
    }
  }
}
