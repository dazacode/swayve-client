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
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../database/app_database.dart';
import '../models/installed_plugin.dart';
import '../models/music_library.dart';
import '../models/track.dart';
import '../services/app_paths.dart';
import '../services/library_store.dart';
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

/// Reads the installed plugins and turns what they know into library rows.
class PluginCatalog extends ChangeNotifier {
  PluginCatalog({
    required PluginManager plugins,
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    http.Client? httpClient,
  }) : _plugins = plugins,
       _db = database,
       _library = library,
       _paths = paths,
       _http = httpClient ?? http.Client() {
    // Rows belonging to a plugin that is no longer running are rows nothing
    // can play, so they go when it does. Claimed here rather than called from
    // the settings screen: switching a plugin off has to have the same
    // consequence however it was switched off.
    _plugins.onDeactivated = _forget;
  }

  final PluginManager _plugins;
  final AppDatabase _db;
  final LibraryStore _library;
  final AppPaths _paths;
  final http.Client _http;

  /// How many results to ask each plugin for.
  ///
  /// Twenty is the SDK's own default and is about the number a phone screen
  /// can show before somebody stops reading. It is a ceiling per kind rather
  /// than a total — see `SwayveSearchQuery.limit`.
  static const _searchLimit = 20;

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
  Future<PluginSearchOutcome> search(String text) async {
    final query = text.trim();
    final sources = _plugins.active
        .where((e) => e.context.registeredSearchProviders.isNotEmpty)
        .toList();
    if (query.isEmpty || sources.isEmpty) return PluginSearchOutcome.empty;

    final generation = ++_searchGeneration;
    _searching = true;
    notifyListeners();

    final request = SwayveSearchQuery(
      text: query,
      // Tracks only. The SDK asks a provider to honour `kinds` and says
      // plainly that returning what was not asked for wastes the user's
      // bandwidth — and albums and artists are not wanted here, because this
      // app derives both from the songs it holds. A plugin album becomes an
      // album the moment its tracks are in the table.
      kinds: const {SwayveSearchKind.track},
      limit: _searchLimit,
    );

    final answers = await Future.wait([
      for (final entry in sources) _searchOne(entry, request),
    ]);
    if (generation != _searchGeneration) return PluginSearchOutcome.empty;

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
      for (final track in answer.tracks) {
        found.add((track: track, pluginId: answer.pluginId));
      }
    }

    final ids = _file(found);
    _searching = false;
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
  Future<_PluginAnswer> _searchOne(
    ({InstalledPlugin plugin, PluginHostContext context}) entry,
    SwayveSearchQuery query,
  ) async {
    final cancel = _Deadline();
    try {
      final results = await Future.wait([
        for (final provider in entry.context.registeredSearchProviders)
          provider.search(query, cancel: cancel),
      ]).timeout(SwayveTimeouts.operation);

      return _PluginAnswer(
        pluginId: entry.plugin.id,
        tracks: [for (final result in results) ...result.tracks],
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
  List<String> _file(List<({SwayveTrack track, String pluginId})> found) {
    if (found.isEmpty) return const [];

    final seenAt = DateTime.now();
    final rows = <Track>[];
    final ids = <String>[];
    final already = <String>{};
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
          existing: _db.trackById(id),
        ),
      );
    }

    _db.upsertTracks(rows);
    _library.reload();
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
  Future<void> _fillArtwork(
    List<({SwayveTrack track, String pluginId})> found, {
    required int generation,
  }) async {
    final wanted = <String, Uri>{};
    for (final entry in found) {
      final uri = pluginArtworkUri(entry.track);
      if (uri == null) continue;
      wanted[entry.track.id.uri] = uri;
    }
    if (wanted.isEmpty) return;

    final updated = <Track>[];
    await Future.wait([
      for (final MapEntry(key: id, value: uri) in wanted.entries)
        _cacheOne(id, uri).then((path) {
          if (path == null) return;
          final row = _db.trackById(id);
          if (row == null || row.artworkPath == path) return;
          updated.add(row.copyWith(artworkPath: path));
        }),
    ]);

    if (updated.isEmpty || generation != _searchGeneration) return;
    _db.upsertTracks(updated);
    _library.reload();
  }

  /// One cover on disk, or null when it could not be had.
  ///
  /// Keyed by the track's hash rather than by its album key, which is what
  /// scanned covers use. A plugin publishes artwork per item — a service's
  /// search results are thumbnails, not sleeves — so filing them by album
  /// would have twelve songs of an unknown album overwrite each other's cover
  /// in turn.
  Future<String?> _cacheOne(String mediaIdUri, Uri image) async {
    final path = _paths.artworkFile('plugin-${pluginArtworkKey(mediaIdUri)}');
    final file = File(path);
    if (file.existsSync() && file.lengthSync() > 0) return path;

    try {
      final response = await _http
          .get(image)
          .timeout(SwayveTimeouts.request);
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) return null;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(response.bodyBytes);
      return path;
    } catch (_) {
      return null;
    }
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
    notifyListeners();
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
    _plugins.onDeactivated = null;
    _http.close();
    super.dispose();
  }
}

/// The filename a plugin item's cover is cached under.
///
/// The hash rather than the raw media id: an id is opaque and may contain
/// slashes, colons and anything else a provider felt like, none of which
/// belong in a path. The hash is hex and is already this song's identity
/// everywhere else in the app.
String pluginArtworkKey(String mediaIdUri) {
  final id = SwayveMediaId.tryParse(mediaIdUri);
  return id == null ? mediaIdUri.hashCode.toRadixString(16) : pluginTrackHash(id);
}

class _PluginAnswer {
  const _PluginAnswer({
    required this.pluginId,
    required this.tracks,
    required this.partial,
  }) : failure = null;

  const _PluginAnswer.failed({required this.pluginId, required this.failure})
    : tracks = const [],
      partial = true;

  final String pluginId;
  final List<SwayveTrack> tracks;
  final bool partial;
  final PluginFailure? failure;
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
