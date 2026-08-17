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
import 'package:http/http.dart' as http;
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../database/app_database.dart';
import '../models/installed_plugin.dart';
import '../models/music_library.dart';
import '../models/track.dart';
import '../services/app_paths.dart';
import '../services/library_store.dart';
import 'plugin_cover_art.dart';
import 'plugin_host_context.dart';
import 'plugin_manager.dart';
import 'plugin_track_mapper.dart';

/// What one plugin was unable to do, in words worth showing somebody.
class PluginFailure {
  const PluginFailure({required this.pluginName, required this.message});

  final String pluginName;

  /// Already a plain sentence: `SwayvePluginException.message` is written to
  /// be read, and anything else is reduced to one before it gets here.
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

/// What a metadata repair would cost, worked out before any of it is spent.
///
/// See [PluginCatalog.repairPluginMetadata] for what is being repaired and why
/// the unit is a release.
class MetadataRepairPlan {
  const MetadataRepairPlan({
    required this.releases,
    required this.unreachableRows,
    required this.unreachablePlugins,
  });

  /// One entry per release to be re-asked about, biggest first.
  final List<({String pluginId, String albumId, int trackCount})> releases;

  /// Rows whose plugin cannot be asked, because it is not running or registered
  /// no catalogue. Reported rather than skipped silently: switching the plugin
  /// back on and repeating the repair is the fix, and somebody has to be told
  /// that is what is left to do.
  final int unreachableRows;

  /// The names of those plugins, for saying which.
  final List<String> unreachablePlugins;

  int get trackCount =>
      releases.fold(0, (total, release) => total + release.trackCount);

  bool get isEmpty => releases.isEmpty;
}

/// Where a running repair has got to.
class MetadataRepairProgress {
  const MetadataRepairProgress({
    required this.releasesDone,
    required this.releasesTotal,
    required this.tracksRepaired,
    this.current,
  });

  final int releasesDone;
  final int releasesTotal;

  /// Songs actually put right so far — which is the number a person cares
  /// about, since nobody counts in releases.
  final int tracksRepaired;

  /// The release being asked about right now.
  final String? current;

  double get fraction => releasesTotal == 0 ? 1 : releasesDone / releasesTotal;
}

/// How a repair ended.
class MetadataRepairOutcome {
  const MetadataRepairOutcome({
    required this.releasesAsked,
    required this.releasesAnswered,
    required this.tracksRepaired,
    required this.sleevesDropped,
    required this.unreachableRows,
    required this.unreachablePlugins,
    this.cancelled = false,
    this.stoppedOn,
  });

  final int releasesAsked;

  /// The releases whose own service actually described them again. Lower than
  /// [releasesAsked] when a record has been taken down or the network faltered.
  final int releasesAnswered;

  /// Rows whose text the service's answer changed. A repair that reports zero
  /// found nothing wrong, which after the fix is the expected answer.
  final int tracksRepaired;

  /// Rows that had a wrongly matched sleeve taken off them.
  final int sleevesDropped;

  final int unreachableRows;
  final List<String> unreachablePlugins;

  /// True when somebody stopped it. What was repaired stays repaired.
  final bool cancelled;

  /// Why it gave up early, when it did.
  final String? stoppedOn;

  /// Releases asked about that their service would not describe.
  int get releasesUnanswered => releasesAsked - releasesAnswered;

  /// Whether there is anything left for a second run to do.
  bool get isComplete =>
      !cancelled &&
      stoppedOn == null &&
      releasesUnanswered == 0 &&
      unreachableRows == 0;
}

/// Reads the installed plugins and turns what they know into library rows.
class PluginCatalog extends ChangeNotifier {
  PluginCatalog({
    required PluginManager plugins,
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    http.Client? httpClient,
    PluginCoverArt? coverArt,
  }) : _plugins = plugins,
       _db = database,
       _library = library,
       _paths = paths,
       _http = httpClient ?? http.Client(),
       _covers = coverArt ?? PluginCoverArt(paths: paths) {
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
  }

  final PluginManager _plugins;
  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;
  final http.Client _http;
  final PluginCoverArt _covers;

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

  /// How many covers to fetch at once.
  ///
  /// Six is about what one radio keeps busy without the requests starving each
  /// other. See [_fillArtwork] for why the whole page at once is slower than it
  /// looks.
  static const _artworkAtATime = 6;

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

  // ---------------------------------------------------------------- search

  /// Asks every enabled plugin about [text] and files what comes back.
  ///
  /// Returns [PluginSearchOutcome.empty] immediately when no plugin is running
  /// or the query is blank, without touching the database or notifying —
  /// Explore calls this on every settled keystroke and the overwhelmingly
  /// common case is an app with no plugins at all.
  Future<PluginSearchOutcome> search(String text) {
    final query = text.trim();
    // A new question, so nothing about the last one's position survives it.
    _searchedFor = query;
    _searchCursors.clear();
    return _searchPage(query, more: false);
  }

  /// The query the cursors below belong to. Empty when nothing is being
  /// searched.
  String _searchedFor = '';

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
    final sources = _plugins.active
        .where((e) => e.context.registeredSearchProviders.isNotEmpty)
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
    unawaited(_fillArtwork(found, generation: generation));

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
          pluginName: entry.plugin.name,
          message: _describe(error, entry.plugin.name),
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
  List<String> _file(
    List<({SwayveTrack track, String pluginId})> found, {
    String? albumArtist,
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
    _library.reload();
    // Rows were written under a `plugin:<id>` origin, so a plugin library is a
    // different size than it was. Recorded rather than notified: every caller
    // of this notifies for its own reasons a line or two later, and a second
    // notification here would double every one of them.
    _librariesRevision++;
    return ids;
  }

  /// Downloads the covers for a batch of results into the artwork cache.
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
  ///
  /// [upgradeSleeves] is false for exactly one caller: the repair, which has
  /// just taken wrongly matched sleeves *off* these rows and wants the plugin's
  /// own artwork back rather than another trip to the archive it is undoing.
  Future<void> _fillArtwork(
    List<({SwayveTrack track, String pluginId})> found, {
    int? generation,
    bool upgradeSleeves = true,
  }) async {
    // The sleeve hunt, started here and never waited on.
    //
    // It runs alongside the downloads below rather than after them because the
    // two do not contend: this one spends almost all of its time waiting out
    // somebody else's rate limit, and the service's own covers are what the
    // screen draws in the meantime.
    if (upgradeSleeves) {
      unawaited(
        _upgradeCovers([
          for (final entry in found) entry.track.id.uri,
        ], generation: generation),
      );
    }

    final wanted = <String, Uri>{};
    for (final entry in found) {
      final uri = pluginArtworkUri(entry.track);
      if (uri == null) continue;
      wanted[entry.track.id.uri] = uri;
    }
    if (wanted.isEmpty) return;

    // Downloaded a few at a time rather than all at once.
    //
    // `Future.wait` over the whole page opened fifty sockets from a phone,
    // which is slower than it sounds: they contend for the same radio, the
    // first image finishes no sooner than the last, and on a weak connection
    // enough of them time out that the page ends up with holes in it. A small
    // window keeps the link saturated and lets the covers land in roughly the
    // order somebody is scrolling past them.
    final paths = <String, String>{};
    final queue = wanted.entries.toList();
    for (var start = 0; start < queue.length; start += _artworkAtATime) {
      final slice = queue.skip(start).take(_artworkAtATime);
      await Future.wait([
        for (final MapEntry(key: id, value: uri) in slice)
          _cacheOne(id, uri).then((path) {
            if (path != null) paths[id] = path;
          }),
      ]);
      // Abandoned as soon as the answer stops being wanted, rather than after
      // every image has been paid for. A search whose query has moved on is
      // fetching decoration for a list nobody is looking at.
      if (generation != null && generation != _searchGeneration) return;
    }
    if (paths.isEmpty) return;

    // One statement for the rows, for the same reason as in [_file].
    final rows = _db.tracksByIds(paths.keys);
    final updated = <Track>[
      for (final MapEntry(key: id, value: path) in paths.entries)
        if (rows[id] case final row? when row.artworkPath != path)
          row.copyWith(artworkPath: path),
    ];

    if (updated.isEmpty) return;
    if (generation != null && generation != _searchGeneration) return;
    _db.upsertTracks(updated);
    _library.reload();
  }

  /// Retries the cover for every row of [pluginId]'s library that still has
  /// none.
  ///
  /// [_fillArtwork] only ever sees a track at the moment it arrives from a
  /// search, a browse page or an album lookup. A row that missed its cover
  /// then — a request lost to a bad connection, or a row filed by an older
  /// build of the plugin that had not yet learned a fallback for it — is
  /// never asked about again: nothing before this re-read a row already
  /// sitting in the table, so a cover that would now succeed stayed missing
  /// for as long as the row did.
  ///
  /// `SwayveArtworkProvider` is what closes that gap. It is registered by a
  /// plugin under the `artwork` capability specifically to answer "what does
  /// this id look like", with no search result or album page needed to carry
  /// an image along — and until now nothing on this side ever called it. A
  /// plugin that registers none is asked for nothing.
  Future<void> _fillMissingArtwork(String pluginId) async {
    final entry = _entryFor(pluginId);
    if (entry == null) return;
    final providers = entry.context.registeredArtworkProviders;
    if (providers.isEmpty) return;
    final provider = providers.first;

    final stuck = _db
        .tracksFromOrigin(Track.originForPlugin(pluginId))
        .where((row) => row.artworkPath == null)
        .toList();
    if (stuck.isEmpty) return;

    final wanted = <String, Uri>{};
    for (final row in stuck) {
      final mediaId = row.mediaId;
      if (mediaId == null) continue;
      final id = SwayveMediaId.tryParse(mediaId);
      if (id == null) continue;
      SwayveImageRef? image;
      try {
        image = await provider
            .artwork(id, size: SwayveArtworkSize.large)
            .timeout(SwayveTimeouts.operation);
      } catch (_) {
        // Best-effort, same as [_fillArtwork]: a row that still has no cover
        // after this is exactly where it started, not worse off.
        continue;
      }
      if (image != null) wanted[row.id] = image.uri;
    }
    if (wanted.isEmpty) return;

    // Downloaded a few at a time, for the same reason as [_fillArtwork].
    final paths = <String, String>{};
    final queue = wanted.entries.toList();
    for (var start = 0; start < queue.length; start += _artworkAtATime) {
      final slice = queue.skip(start).take(_artworkAtATime);
      await Future.wait([
        for (final MapEntry(key: id, value: uri) in slice)
          _cacheOne(id, uri).then((path) {
            if (path != null) paths[id] = path;
          }),
      ]);
    }
    if (paths.isEmpty) return;

    final rows = _db.tracksByIds(paths.keys);
    final updated = <Track>[
      for (final MapEntry(key: id, value: path) in paths.entries)
        if (rows[id] case final row? when row.artworkPath != path)
          row.copyWith(artworkPath: path),
    ];
    if (updated.isEmpty) return;
    _db.upsertTracks(updated);
    _library.reload();
  }

  /// Replaces a release's cover with the sleeve, where the archive has one.
  ///
  /// ## The cover, and nothing else
  ///
  /// This briefly wrote the release's title, credited artist, year and track
  /// listing over the rows as well. It no longer does, and must not again: a
  /// plugin row's text is the service's to answer for, and a second opinion
  /// matched by name desynchronised rows from the catalogue they belong to —
  /// most visibly by crediting songs to a stranger, or to the placeholder that
  /// went out in the query. See `plugin_cover_art.dart` for the full account.
  ///
  /// ## Why this runs after everything else
  ///
  /// It is the slowest thing in this file by two orders of magnitude, and it is
  /// the least important. MusicBrainz asks for one request a second, so eight
  /// releases is eight seconds — but nothing is waiting on it: the rows are
  /// already filed, the service's own artwork is already downloaded and drawn,
  /// and this only ever swaps a good picture for a better one. Somebody who
  /// never looks at the album page never notices it happened, which is the
  /// correct amount of attention for it to demand.
  ///
  /// ## Why the whole release is rewritten at once
  ///
  /// A sleeve belongs to the record, not to the song, so the cover that arrives
  /// for one track is the cover for all twelve. Writing it to only the row that
  /// prompted the lookup would leave an album page where one song is drawn from
  /// the archive and the other eleven from the service — visibly two different
  /// pictures of the same record.
  ///
  /// ## Why it asks permission first
  ///
  /// It sends an album and an artist name to a third party, which is the exact
  /// thing `SettingKeys.metadataLookup` exists to be asked about — and the
  /// settings screen says so in those words. The two hand-driven editors have
  /// always checked it. This did not: it was the one MusicBrainz request in the
  /// app that nobody had agreed to, made on every search, for rows somebody was
  /// only scrolling past. A switch that the background sweep ignores is not a
  /// switch.
  ///
  /// [generation] is the search this belongs to, and null for a browse or an
  /// album, exactly as in [_fillArtwork].
  Future<void> _upgradeCovers(
    Iterable<String> trackIds, {
    int? generation,
  }) async {
    if (!_db.getBoolSetting(SettingKeys.metadataLookup)) return;

    bool superseded() => generation != null && generation != _searchGeneration;
    if (superseded()) return;

    final rows = _db.tracksByIds(trackIds).values;
    final requests = coverRequestsFor(rows);
    if (requests.isEmpty) return;

    await _covers.fetch(
      requests,
      isCancelled: superseded,
      onFound: (albumId, path) {
        // Read fresh rather than from the batch above: a lookup takes seconds,
        // and in that time the same release may have gained rows from another
        // search or had a download land on one of them.
        final ofRelease = <Track>[
          for (final row in _db.tracksFromAlbum(albumId))
            if (row.artworkPath != path) row.copyWith(artworkPath: path),
        ];
        if (ofRelease.isEmpty) return;
        _db.upsertTracks(ofRelease);
        _library.reload();
      },
    );
  }

  // --------------------------------------------------------------- repairing

  /// Whether a repair is running now.
  bool get isRepairing => _repairing;
  bool _repairing = false;
  bool _repairCancelled = false;

  /// Where the running repair has got to, or null when none is.
  MetadataRepairProgress? get repairProgress => _repairProgress;
  MetadataRepairProgress? _repairProgress;

  /// Stops the repair after the release in flight.
  ///
  /// Nothing is rolled back, because nothing needs to be: each release is put
  /// right in its own write, so a repair stopped half way through has fixed
  /// half the library rather than left it in a third state. Running it again
  /// picks up where it stopped in the only sense that matters — the releases
  /// already correct are re-fetched and found to need no change.
  void cancelRepair() {
    if (!_repairing) return;
    _repairCancelled = true;
    notifyListeners();
  }

  /// What a repair would cost, worked out without asking anybody anything.
  MetadataRepairPlan planRepair() {
    final counts = _db.pluginTrackCounts();
    final releases = <({String pluginId, String albumId, int trackCount})>[];
    var unreachableRows = 0;
    final unreachable = <String>[];

    for (final MapEntry(key: pluginId, value: rowCount) in counts.entries) {
      // Only a running plugin can answer for its own catalogue. A plugin that
      // is installed but switched off, or uninstalled while its rows survived,
      // is a real and reportable case rather than one to fail on: switching it
      // back on and running this again is the fix, and saying so is better
      // than silently repairing four libraries out of five.
      final entry = _entryFor(pluginId);
      if (entry == null || entry.context.registeredCatalogProviders.isEmpty) {
        unreachableRows += rowCount;
        // Named rather than identified. The message this ends up in asks
        // somebody to switch a plugin back on, and "app.example.plugins.alpha"
        // is not what the switch is labelled — the manager still holds the
        // name of a plugin that is installed but not running, which is the
        // case this branch exists for.
        unreachable.add(_nameOf(pluginId));
        continue;
      }
      final byAlbum = _db.pluginAlbumTrackCounts(
        Track.originForPlugin(pluginId),
      );
      for (final MapEntry(key: albumId, value: count) in byAlbum.entries) {
        releases.add((
          pluginId: pluginId,
          albumId: albumId,
          trackCount: count,
        ));
      }
    }

    // Biggest first, so a repair somebody stops early has put the most songs
    // right — the same reasoning `TaggingRunner.planFor` orders its units by.
    releases.sort((a, b) {
      final bySize = b.trackCount.compareTo(a.trackCount);
      return bySize != 0 ? bySize : a.albumId.compareTo(b.albumId);
    });

    return MetadataRepairPlan(
      releases: releases,
      unreachableRows: unreachableRows,
      unreachablePlugins: unreachable,
    );
  }

  /// Puts plugin rows back to what their own service says about them.
  ///
  /// ## What this is repairing
  ///
  /// For a while [_upgradeCovers] also wrote MusicBrainz's account of a release
  /// — its title, credited artist, year and per-track titles and numbering —
  /// over the rows filed under it. That was wrong in principle, and in practice
  /// it went wrong in the worst available way: a search result carries no album
  /// for a single, so the query went out as the mapper's `Unknown album`
  /// placeholder, MusicBrainz matched a real release of that name at full
  /// confidence, and its credits landed on every row of the release. Songs the
  /// service had named correctly ended up credited to a stranger.
  ///
  /// The write went into the `tracks` table itself rather than the corrections
  /// overlay, so there is nothing to revert and no record of which rows were
  /// touched. That is why this is a sweep and not a targeted undo: **every**
  /// plugin release is re-fetched and re-filed, because there is no way to tell
  /// a damaged row from an intact one by looking at it.
  ///
  /// ## Why re-asking the plugin is the whole repair
  ///
  /// The service is the authority for its own catalogue, so its answer is not a
  /// best guess at the original values — it *is* the original values. Re-filing
  /// goes through [_file], which means [pluginTrackToTrack] merges each row with
  /// the copy already in the table: the downloaded file, its size and spec, the
  /// play count, the date it was added and the cached artwork are all carried
  /// across, and the like was never in this table to begin with. A repair
  /// therefore costs nothing a person would notice losing.
  ///
  /// One thing is deliberately *not* carried across: a cached sleeve. It was
  /// fetched for the same wrongly matched release as the text, so it is a
  /// picture of the wrong record, and it is dropped here so the plugin's own
  /// artwork can be fetched again in its place — see [isCachedSleeve].
  ///
  /// ## Its cost
  ///
  /// One request to the plugin's own service per release, run one at a time.
  /// Not MusicBrainz's rate limit this time but somebody's API all the same, so
  /// it is sequential and cancellable rather than a fan-out.
  Future<MetadataRepairOutcome> repairPluginMetadata({
    void Function(MetadataRepairProgress)? onProgress,
  }) async {
    if (_repairing) {
      return const MetadataRepairOutcome(
        releasesAsked: 0,
        releasesAnswered: 0,
        tracksRepaired: 0,
        sleevesDropped: 0,
        unreachableRows: 0,
        unreachablePlugins: [],
        stoppedOn: 'A repair is already running.',
      );
    }

    final plan = planRepair();
    _repairing = true;
    _repairCancelled = false;

    var answered = 0;
    var asked = 0;
    var repaired = 0;
    var sleeves = 0;
    var consecutiveFailures = 0;
    String? stoppedOn;

    void report(int done, String? current) {
      _repairProgress = MetadataRepairProgress(
        releasesDone: done,
        releasesTotal: plan.releases.length,
        tracksRepaired: repaired,
        current: current,
      );
      onProgress?.call(_repairProgress!);
      notifyListeners();
    }

    try {
      report(0, null);

      // Every wrongly matched sleeve goes in one write, before a single request
      // is made. Done up front rather than per release so that a repair
      // somebody cancels has still taken the wrong pictures off the rows it
      // never reached — those rows keep their bad text, which the plugin will
      // correct on the next search, but a sleeve has nothing that would ever
      // come back and replace it.
      sleeves = _dropCachedSleeves();

      for (final release in plan.releases) {
        if (_repairCancelled) break;
        asked++;
        report(asked - 1, release.albumId);

        final outcome = await _refileRelease(release.pluginId, release.albumId);
        if (outcome == null) {
          // The plugin could not answer for this release — it has been taken
          // down, the network went away, or the id is one it no longer mints.
          // A run of them means the service is not answering at all, and
          // grinding through four hundred more to be told so four hundred
          // times helps nobody. Three is the signal; one dead release is not.
          consecutiveFailures++;
          if (consecutiveFailures >= 3) {
            stoppedOn =
                'The plugin stopped answering, so the repair stopped too. '
                'What it had already put right has been kept.';
            break;
          }
          continue;
        }
        consecutiveFailures = 0;
        answered++;
        repaired += outcome;
      }
    } finally {
      _repairing = false;
      _repairProgress = null;
      _librariesRevision++;
      notifyListeners();
    }

    return MetadataRepairOutcome(
      releasesAsked: asked,
      releasesAnswered: answered,
      tracksRepaired: repaired,
      sleevesDropped: sleeves,
      unreachableRows: plan.unreachableRows,
      unreachablePlugins: plan.unreachablePlugins,
      cancelled: _repairCancelled,
      stoppedOn: stoppedOn,
    );
  }

  /// Takes every wrongly matched sleeve off the rows carrying one.
  ///
  /// Returns how many rows lost a picture, which is worth reporting: it is the
  /// visible half of the repair, and the half that takes a moment to come back.
  ///
  /// The files themselves are left on disk, exactly as [_cacheOne] leaves a
  /// superseded cover. They are a few kilobytes each, no row points at them any
  /// more, and they go with the rest when a plugin is switched off.
  int _dropCachedSleeves() {
    final cleared = <Track>[
      // The query narrows by filename; [isCachedSleeve] is what actually
      // decides, so a plugin cover that happened to contain the word is not
      // thrown away on the strength of a `LIKE`.
      for (final row in _db.pluginTracksWithCachedSleeve(sleevePrefix))
        if (row.artworkPath case final path? when isCachedSleeve(path))
          row.copyWith(clearArtworkPath: true),
    ];
    if (cleared.isEmpty) return 0;
    _db.upsertTracks(cleared);
    _library.reload();
    return cleared.length;
  }

  /// Asks [pluginId] to describe [albumId] again and re-files what it says.
  ///
  /// Returns how many rows the plugin's answer actually changed, or null when
  /// it could not answer at all — a distinction the caller needs, because a
  /// release that came back already correct is a success and one that came back
  /// not at all is not.
  Future<int?> _refileRelease(String pluginId, String albumId) async {
    final id = SwayveMediaId.tryParse(albumId);
    if (id == null) return null;
    final entry = _entryFor(pluginId);
    if (entry == null) return null;

    final before = {
      for (final row in _db.tracksFromAlbum(albumId)) row.id: row,
    };
    if (before.isEmpty) return 0;

    final cancel = _Deadline();
    SwayveAlbum? release;
    try {
      // The first provider that knows this release wins, exactly as in
      // [openAlbum] — `album` answers null for an id it did not mint rather
      // than throwing, which is the signal to ask the next one.
      for (final provider in entry.context.registeredCatalogProviders) {
        release = await provider
            .album(id, cancel: cancel)
            .timeout(SwayveTimeouts.operation);
        if (release != null) break;
      }
    } catch (_) {
      cancel.cancel();
      return null;
    }

    // A plugin that no longer holds this record cannot put it right, and an
    // empty listing must not be read as "the record has no songs" — the rows
    // are left exactly as they are for the next run to try again.
    if (release == null || release.tracks.isEmpty) return null;

    final credit = release.artistsLabel.trim();
    final found = [
      for (final track in release.tracks)
        (track: track, pluginId: pluginId),
    ];
    _file(found, albumArtist: credit.isEmpty ? null : credit);

    // What the service's answer actually put back, counted against the rows as
    // they were rather than reported as "every row we wrote". A release the
    // damage never reached re-files identically and correctly reports nothing.
    var changed = 0;
    for (final row in _db.tracksFromAlbum(albumId)) {
      final was = before[row.id];
      if (was == null) continue;
      if (was.title != row.title ||
          was.artist != row.artist ||
          was.albumArtist != row.albumArtist ||
          was.album != row.album ||
          was.year != row.year ||
          was.trackNumber != row.trackNumber ||
          was.discNumber != row.discNumber) {
        changed++;
      }
    }

    // The plugin's own artwork, for the rows whose sleeve was just dropped —
    // and only that. A repair that re-ran the sleeve hunt would be undoing its
    // own work one release behind itself.
    //
    // Not awaited: it is a picture, the text is already right, and making the
    // repair wait on an image per release would double how long it takes.
    unawaited(_fillArtwork(found, upgradeSleeves: false));
    return changed;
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
  ///
  /// Opening the page is also what retries any row that is still missing its
  /// cover — see [_fillMissingArtwork]. That call is unconditional, unlike the
  /// page fetch above it: a library already fully asked for in this session
  /// still has rows worth trying again, and the check is cheap enough that
  /// asking it every visit is no waste.
  ///
  /// Fired before the page fetch, not after, and that ordering is load-bearing
  /// rather than cosmetic: [_fillMissingArtwork] takes its snapshot of which
  /// rows are stuck synchronously, before anything below it runs, so a row
  /// this same call is about to insert is never read back mid-download and
  /// mistaken for one that has been sitting there unanswered. Its own cover
  /// is [_browse]'s job below, not this one's.
  Future<void> browse(String pluginId) async {
    unawaited(_fillMissingArtwork(pluginId));
    await _browse(pluginId, more: false);
  }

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
    notifyListeners();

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
    } catch (error) {
      // The host's own deadline, applied regardless of what the plugin did
      // with the token — the same contract [_searchOne] works to.
      cancel.cancel();
      failure = PluginFailure(
        pluginName: entry.plugin.name,
        message: _describe(error, entry.plugin.name),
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

  // ---------------------------------------------------------------- albums

  /// Which releases have been looked up, so one is fetched once per session.
  final Map<String, _Browse> _albums = {};

  /// Whether [albumId]'s listing is being fetched right now.
  bool isOpeningAlbum(String albumId) => _albums[albumId]?.loading ?? false;

  /// Why [albumId]'s listing could not be read, when it could not be.
  PluginFailure? albumFailure(String albumId) => _albums[albumId]?.failure;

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
    notifyListeners();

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
        pluginName: entry.plugin.name,
        message: _describe(error, entry.plugin.name),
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
    notifyListeners();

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
        pluginName: entry.plugin.name,
        message: _describe(error, entry.plugin.name),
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

  /// What [pluginId] is called, falling back to the id when nothing installed
  /// answers to it — a plugin whose rows outlived its uninstall.
  String _nameOf(String pluginId) {
    for (final plugin in _plugins.installed) {
      if (plugin.id == pluginId) return plugin.name;
    }
    return pluginId;
  }

  /// The running plugin with this id, or null when it is not one.
  ({InstalledPlugin plugin, PluginHostContext context})? _entryFor(String id) {
    for (final entry in _plugins.active) {
      if (entry.plugin.id == id) return entry;
    }
    return null;
  }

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

  /// Whatever went wrong, as one sentence somebody can read.
  String _describe(Object error, String pluginName) => switch (error) {
    SwayvePluginException(:final message) => message,
    TimeoutException() => '$pluginName took too long to answer.',
    _ => '$pluginName could not be reached.',
  };

  @override
  void dispose() {
    _plugins
      ..onDeactivated = null
      ..removeListener(_librariesChanged);
    _http.close();
    _covers.close();
    super.dispose();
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

  bool get hasMore => cursors.any((cursor) => cursor != null);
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
