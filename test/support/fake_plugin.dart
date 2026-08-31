/// A plugin that answers from a script instead of from a service.
///
/// Every real plugin reaches its own network by definition, so a test that
/// wants to prove the *host's* behaviour — that a plugin's tracks become a
/// library, that disabling one takes its rows with it, that a search fans out
/// and isolates one source's failure — cannot use one. This is the plugin
/// those tests use: it registers the same provider interfaces a real one does,
/// returns exactly what the test put in it, and opens nothing.
library;

import 'dart:async';

import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/installed_plugin.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

/// Builds the manifest JSON a fake plugin's database row carries.
///
/// The `media` block is what the host reads to decide whether a plugin's music
/// can be streamed and whether it can be kept, so it is the part most tests
/// vary.
Map<String, Object?> fakeManifestJson({
  required String id,
  required String name,
  bool streamable = true,
  bool downloadable = false,
  List<String> capabilities = const <String>['search', 'streaming'],
  Set<String>? supportedHosts,
}) => <String, Object?>{
  'schemaVersion': 1,
  'id': id,
  'name': name,
  'version': '1.0.0',
  'swayvePluginApi': 1,
  'minimumSwayveVersion': '0.1.0',
  'runtime': 'compiled',
  'platforms': <String>['android', 'ios', 'windows'],
  'capabilities': capabilities,
  'permissions': <String>['network'],
  'entrypoint': 'fake',
  'media': <String, Object?>{
    'streamable': streamable,
    'downloadable': downloadable,
    'offlineCache': false,
  },
  if (supportedHosts != null)
    'source': <String, Object?>{
      'sourceId': id,
      'displayName': name,
      'supportedHosts': supportedHosts.toList(),
    },
};

/// Writes an installed, enabled plugin row straight into [db].
///
/// Faster and clearer than importing a bundle: what these tests are about
/// begins *after* a plugin is installed, and going through the bundle reader
/// to get there would be testing the importer again.
InstalledPlugin installFakePlugin(
  AppDatabase db, {
  required String id,
  required String name,
  bool streamable = true,
  bool downloadable = false,
  bool enabled = true,
  List<String> capabilities = const <String>['search', 'streaming'],
  Set<String>? supportedHosts,
}) {
  final record = InstalledPlugin(
    id: id,
    name: name,
    version: '1.0.0',
    manifestJson: fakeManifestJson(
      id: id,
      name: name,
      streamable: streamable,
      downloadable: downloadable,
      capabilities: capabilities,
      supportedHosts: supportedHosts,
    ),
    enabled: enabled,
    installedAt: DateTime(2026, 1, 1),
  );
  db.upsertPlugin(record);
  return record;
}

/// A search provider that answers from a fixed list, or throws.
final class FakeSearchProvider implements SwayveSearchProvider {
  FakeSearchProvider({
    this.tracks = const <SwayveTrack>[],
    this.pages,
    this.failure,
    this.partial = false,
    this.delay,
  });

  /// What every query comes back with, when this provider does not page.
  List<SwayveTrack> tracks;

  /// Scripted pages, read in order, when this provider does page.
  ///
  /// A page carries a cursor whenever another entry follows it, which is the
  /// SDK's own definition of "there is more" — and the last one carries none,
  /// which is what a host has to notice in order to stop asking.
  ///
  /// Null leaves [tracks] answering every query with no cursor at all, which is
  /// what a provider that cannot page looks like.
  List<List<SwayveTrack>>? pages;

  /// The cursor a page at [index] hands back, or null at the end.
  static String? _cursorAfter(int index, int count) =>
      index + 1 < count ? 'page-${index + 1}' : null;

  /// Thrown instead of answering, when set. Proves a broken plugin does not
  /// sink a search that other plugins answered.
  Object? failure;

  /// Whether the answer claims to be incomplete.
  bool partial;

  /// Held before answering, so a test can prove a slow source does not block
  /// the ones beside it.
  Duration? delay;

  /// Every query this provider has been asked.
  final List<SwayveSearchQuery> queries = <SwayveSearchQuery>[];

  @override
  Future<SwayveSearchResult> search(
    SwayveSearchQuery query, {
    SwayveCancellationToken? cancel,
  }) async {
    queries.add(query);
    if (delay != null) await Future<void>.delayed(delay!);
    final Object? thrown = failure;
    if (thrown != null) throw thrown;

    final List<List<SwayveTrack>>? scripted = pages;
    if (scripted == null) {
      return SwayveSearchResult(tracks: tracks, partial: partial);
    }

    // A cursor this provider did not mint reads as the first page. That is the
    // forgiving reading and the right one for a fake: a test that gets the
    // cursor wrong should fail on the results it asserts rather than on an
    // index nobody can see.
    final String? cursor = query.cursor;
    final int index = cursor == null
        ? 0
        : int.tryParse(cursor.split('-').last) ?? 0;
    if (index >= scripted.length) return SwayveSearchResult.empty;

    return SwayveSearchResult(
      tracks: scripted[index],
      cursor: _cursorAfter(index, scripted.length),
      partial: partial,
    );
  }
}

/// A catalogue provider that hands out scripted pages of tracks.
///
/// [pages] is read in order: the first browse takes the first entry, and each
/// one after it takes the next. A page carries a cursor whenever another entry
/// follows it, which is the SDK's own definition of "there is more".
final class FakeCatalogProvider implements SwayveCatalogProvider {
  FakeCatalogProvider({
    this.pages = const <List<SwayveTrack>>[],
    this.failure,
    this.release,
    this.performer,
    this.artistFailure,
  });

  /// What each successive browse comes back with.
  List<List<SwayveTrack>> pages;

  /// What a lookup comes back with, or null for "no such release here".
  SwayveAlbum? release;

  /// What an artist lookup comes back with, or null for "not mine".
  SwayveArtist? performer;

  /// Thrown by [artist] instead of answering, when set.
  ///
  /// Its own field rather than a reuse of [failure], because the two halves of
  /// this provider fail independently in practice and a test that wants a
  /// broken artist lookup should not also have to break browsing.
  Object? artistFailure;

  /// Every album id this provider has been asked to look up.
  final List<SwayveMediaId> lookups = <SwayveMediaId>[];

  /// Every artist id this provider has been asked to look up. What a test
  /// watches to prove the host does not re-ask a page it has already read.
  final List<SwayveMediaId> artistLookups = <SwayveMediaId>[];

  /// Thrown instead of answering, when set.
  Object? failure;

  /// Every browse request this provider has been asked, in order. What a test
  /// watches to prove the host does not re-ask a feed it has already read.
  final List<SwayveBrowseRequest> requests = <SwayveBrowseRequest>[];

  @override
  Future<SwayvePage<SwayveTrack>> tracks(
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async {
    requests.add(request);
    final Object? thrown = failure;
    if (thrown != null) throw thrown;

    // The cursor is this provider's own opaque string, and the only thing it
    // has to be is something it can read back. The page index is that.
    final int index = int.tryParse(request.cursor ?? '0') ?? 0;
    if (index >= pages.length) return const SwayvePage<SwayveTrack>();
    return SwayvePage<SwayveTrack>(
      items: pages[index],
      cursor: index + 1 < pages.length ? '${index + 1}' : null,
    );
  }

  @override
  Future<SwayvePage<SwayveAlbum>> albums(
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async => const SwayvePage<SwayveAlbum>();

  @override
  Future<SwayvePage<SwayveArtist>> artists(
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async => const SwayvePage<SwayveArtist>();

  @override
  Future<SwayveAlbum?> album(
    SwayveMediaId id, {
    SwayveCancellationToken? cancel,
  }) async {
    lookups.add(id);
    final Object? thrown = failure;
    if (thrown != null) throw thrown;
    final SwayveAlbum? found = release;
    // Null rather than an exception for an id this provider did not publish,
    // which is what the SDK asks of a lookup: "not found" and "could not look"
    // are different facts.
    if (found == null || found.id != id) return null;
    return found;
  }

  @override
  Future<SwayveArtist?> artist(
    SwayveMediaId id, {
    SwayveCancellationToken? cancel,
  }) async {
    artistLookups.add(id);
    final Object? thrown = artistFailure;
    if (thrown != null) throw thrown;
    final SwayveArtist? found = performer;
    // Null, not an exception, for an id this provider did not publish — the
    // same rule [album] follows and the signal the host uses to ask the next
    // provider.
    if (found == null || found.id != id) return null;
    return found;
  }
}

/// A playlist provider that hands out a fixed track list for one id.
///
/// Simpler than [FakeCatalogProvider]'s paging: the one thing a test using
/// this needs to prove is that the host falls back to it when no catalogue
/// provider claimed the id as an album, not that it pages a playlist's own
/// listing.
final class FakePlaylistProvider implements SwayvePlaylistProvider {
  FakePlaylistProvider({this.tracksById = const <String, List<SwayveTrack>>{}});

  /// What [playlistTracks] answers for each id's own [SwayveMediaId.value].
  /// Absent keys answer empty, matching a provider that does not recognise
  /// the id.
  Map<String, List<SwayveTrack>> tracksById;

  /// Every playlist id this provider has been asked to look up.
  final List<SwayveMediaId> lookups = <SwayveMediaId>[];

  @override
  Future<SwayvePage<SwayvePlaylist>> playlists(
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async => const SwayvePage<SwayvePlaylist>();

  @override
  Future<SwayvePage<SwayveTrack>> playlistTracks(
    SwayveMediaId id,
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async {
    lookups.add(id);
    final List<SwayveTrack>? found = tracksById[id.value];
    if (found == null) return const SwayvePage<SwayveTrack>();
    return SwayvePage<SwayveTrack>(items: found);
  }
}

/// A stream provider that answers from a fixed source, or throws.
final class FakeStreamProvider implements SwayveStreamProvider {
  FakeStreamProvider({this.source, this.failure});

  /// What every resolution comes back with.
  SwayvePlayableSource? source;

  /// Thrown instead of answering, when set.
  Object? failure;

  /// How many times a resolution has been asked for. What a test watches to
  /// prove the catalogue caches.
  int resolutions = 0;

  /// The hints of the most recent resolution.
  SwayvePlaybackHints? lastHints;

  @override
  Future<SwayvePlayableSource> resolvePlayback(
    SwayveMediaId id, {
    SwayvePlaybackHints hints = SwayvePlaybackHints.defaults,
    SwayveCancellationToken? cancel,
  }) async {
    resolutions++;
    lastHints = hints;
    final Object? thrown = failure;
    if (thrown != null) throw thrown;
    return source ??
        SwayvePlayableSource.directUrl(
          Uri.parse('https://fake.example/${id.value}.m4a'),
        );
  }
}

/// An artist-activity provider that hands out scripted pages, or throws.
///
/// [likedPages]/[repostedPages] are read in order, one entry per call to
/// [likedTracks]/[repostedTracks] — the same "first call takes the first
/// entry" contract [FakeCatalogProvider.pages] uses, and for the same reason:
/// a test asserting a second page arrived only when asked for it needs the
/// two calls to be distinguishable.
final class FakeArtistActivityProvider implements SwayveArtistActivityProvider {
  FakeArtistActivityProvider({
    this.likedPages = const <List<SwayveTrack>>[],
    this.repostedPages = const <List<SwayveTrack>>[],
    this.failure,
  });

  List<List<SwayveTrack>> likedPages;
  List<List<SwayveTrack>> repostedPages;

  /// Thrown instead of answering, when set.
  Object? failure;

  /// Every artist id this provider has been asked about, liked calls first.
  final List<SwayveMediaId> likedLookups = <SwayveMediaId>[];
  final List<SwayveMediaId> repostedLookups = <SwayveMediaId>[];

  int _likedCalls = 0;
  int _repostedCalls = 0;

  @override
  Future<SwayvePage<SwayveTrack>> likedTracks(
    SwayveMediaId artistId,
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async {
    likedLookups.add(artistId);
    final Object? thrown = failure;
    if (thrown != null) throw thrown;
    if (_likedCalls >= likedPages.length) {
      return const SwayvePage<SwayveTrack>();
    }
    final items = likedPages[_likedCalls];
    _likedCalls++;
    return SwayvePage<SwayveTrack>(
      items: items,
      cursor: _likedCalls < likedPages.length ? 'liked-$_likedCalls' : null,
    );
  }

  @override
  Future<SwayvePage<SwayveTrack>> repostedTracks(
    SwayveMediaId artistId,
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async {
    repostedLookups.add(artistId);
    final Object? thrown = failure;
    if (thrown != null) throw thrown;
    if (_repostedCalls >= repostedPages.length) {
      return const SwayvePage<SwayveTrack>();
    }
    final items = repostedPages[_repostedCalls];
    _repostedCalls++;
    return SwayvePage<SwayveTrack>(
      items: items,
      cursor: _repostedCalls < repostedPages.length
          ? 'reposted-$_repostedCalls'
          : null,
    );
  }
}

/// A personal-library provider that hands out scripted pages, or throws.
///
/// [likedPages] is read in order, one entry per call to [likedTracks] — the
/// same "first call takes the first entry" contract [FakeArtistActivityProvider]
/// uses, so a test asserting a second page arrived only when asked for it
/// needs the two calls to be distinguishable.
final class FakeLibraryProvider implements SwayveLibraryProvider {
  FakeLibraryProvider({
    this.likedPages = const <List<SwayveTrack>>[],
    this.failure,
    this.failAtPage,
  });

  List<List<SwayveTrack>> likedPages;

  /// Thrown instead of answering every call, when set.
  Object? failure;

  /// Thrown instead of answering, but only once [_pagesGiven] reaches this
  /// many — lets a test simulate the page *after* some already-succeeded
  /// ones failing, the way an automatic multi-page sync stopping partway
  /// through actually happens, rather than every call failing alike.
  int? failAtPage;

  /// How many times [likedTracks] has been called, including ones that
  /// threw — what a test watches to prove the catalogue does not re-ask.
  int calls = 0;

  /// How many pages have been successfully handed out. Kept apart from
  /// [calls] so a failed attempt — which a test may follow by clearing
  /// [failure] and retrying — does not skip a page it never actually gave
  /// out.
  int _pagesGiven = 0;

  @override
  Future<SwayvePage<SwayveTrack>> likedTracks(
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async {
    calls++;
    if (failAtPage != null && _pagesGiven >= failAtPage!) {
      throw failure ?? const SwayvePluginUnavailableException('Alpha is down.');
    }
    final Object? thrown = failure;
    if (thrown != null) throw thrown;
    if (_pagesGiven >= likedPages.length) {
      return const SwayvePage<SwayveTrack>();
    }
    final items = likedPages[_pagesGiven];
    _pagesGiven++;
    return SwayvePage<SwayveTrack>(
      items: items,
      cursor: _pagesGiven < likedPages.length ? 'liked-$_pagesGiven' : null,
    );
  }
}

/// A metadata-search provider that answers from a fixed list, or throws.
final class FakeMetadataSearchProvider implements SwayveMetadataSearchProvider {
  FakeMetadataSearchProvider({
    this.candidates = const <SwayveMetadataCandidate>[],
    this.urlCandidate,
    this.failure,
    this.urlFailure,
  });

  /// What every [searchTrack] call comes back with.
  List<SwayveMetadataCandidate> candidates;

  /// What [resolveUrl] comes back with, or null for "recognised, found
  /// nothing".
  SwayveMetadataCandidate? urlCandidate;

  /// Thrown instead of answering [searchTrack], when set.
  Object? failure;

  /// Thrown instead of answering [resolveUrl], when set.
  Object? urlFailure;

  /// Every query this provider has been asked.
  final List<SwayveMetadataQuery> queries = <SwayveMetadataQuery>[];

  /// Every URL this provider has been asked to resolve.
  final List<Uri> urls = <Uri>[];

  @override
  Future<List<SwayveMetadataCandidate>> searchTrack(
    SwayveMetadataQuery query, {
    SwayveCancellationToken? cancel,
  }) async {
    queries.add(query);
    final Object? thrown = failure;
    if (thrown != null) throw thrown;
    return candidates;
  }

  @override
  Future<SwayveMetadataCandidate?> resolveUrl(
    Uri url, {
    SwayveCancellationToken? cancel,
  }) async {
    urls.add(url);
    final Object? thrown = urlFailure;
    if (thrown != null) throw thrown;
    return urlCandidate;
  }
}

/// A plugin that registers whatever providers a test hands it.
final class FakePlugin implements SwayvePlugin {
  FakePlugin({
    this.search,
    this.stream,
    this.catalog,
    this.artistActivity,
    this.playlist,
    this.library,
    this.metadataSearch,
  });

  /// Registered when non-null.
  final FakeSearchProvider? search;
  final FakeStreamProvider? stream;

  /// Typed as the interface rather than as [FakeCatalogProvider], so a test
  /// about one particular behaviour can supply a catalogue shaped for it
  /// without every other test losing the convenient default.
  final SwayveCatalogProvider? catalog;

  final SwayveArtistActivityProvider? artistActivity;
  final SwayvePlaylistProvider? playlist;
  final SwayveLibraryProvider? library;
  final FakeMetadataSearchProvider? metadataSearch;

  /// The most recently built instance for each plugin id.
  ///
  /// `PluginManager` builds the plugin itself, from a factory, so a test has
  /// no other way to reach the instance it is about to interrogate.
  static final Map<String, FakePlugin> built = <String, FakePlugin>{};

  /// A factory map suitable for `PluginManager(factories: …)`.
  ///
  /// [make] is called once per activation, so a plugin disabled and re-enabled
  /// gets a fresh instance — exactly as a compiled one does.
  static Map<String, SwayvePluginFactory> factories(
    Map<String, FakePlugin Function()> make,
  ) => <String, SwayvePluginFactory>{
    for (final MapEntry<String, FakePlugin Function()> entry in make.entries)
      entry.key: () {
        final FakePlugin plugin = entry.value();
        built[entry.key] = plugin;
        return plugin;
      },
  };

  @override
  SwayvePluginIdentity get identity => const SwayvePluginIdentity(
    id: 'fake',
    name: 'Fake',
    version: Version(1, 0, 0),
    capabilities: <SwayveCapability>{
      SwayveCapability.search,
      SwayveCapability.streaming,
    },
    permissions: <SwayvePermission>{SwayvePermission.network},
  );

  @override
  Future<void> initialize(SwayvePluginContext context) async {
    if (search != null) context.registerSearchProvider(search!);
    if (stream != null) context.registerStreamProvider(stream!);
    if (catalog != null) context.registerCatalogProvider(catalog!);
    if (artistActivity != null) {
      context.registerArtistActivityProvider(artistActivity!);
    }
    if (playlist != null) context.registerPlaylistProvider(playlist!);
    if (library != null) context.registerLibraryProvider(library!);
    if (metadataSearch != null) {
      context.registerMetadataSearchProvider(metadataSearch!);
    }
  }

  @override
  Future<void> dispose() async {}
}

/// One album, as a plugin would describe it, carrying its own listing.
SwayveAlbum fakePluginAlbum({
  required String pluginId,
  required String value,
  String title = 'A Record',
  String artist = 'An Artist',
  List<SwayveTrack> tracks = const <SwayveTrack>[],
}) => SwayveAlbum(
  id: SwayveMediaId(pluginId, value),
  title: title,
  artists: <SwayveArtistRef>[SwayveArtistRef(name: artist)],
  tracks: tracks,
  availability: SwayveAvailability.streamOnly,
);

/// One track, as a plugin would describe it.
SwayveTrack fakePluginTrack({
  required String pluginId,
  required String value,
  String title = 'A Song',
  String artist = 'An Artist',
  String? album = 'A Record',
  Duration duration = const Duration(minutes: 3),
  Uri? artwork,
  String? albumId,
  String? artistId,
  bool explicit = false,
  SwayveTrackKind kind = SwayveTrackKind.song,
}) => SwayveTrack(
  id: SwayveMediaId(pluginId, value),
  title: title,
  artists: <SwayveArtistRef>[
    SwayveArtistRef(
      name: artist,
      // Null unless a test asks for one, which is the ordinary shape of a
      // search result: a provider names the credit and does not always
      // publish an id to browse it by. `Track.artistMediaId` is null exactly
      // then, and that is what decides whether an artist page has a service
      // behind it at all.
      id: artistId == null ? null : SwayveMediaId(pluginId, artistId),
    ),
  ],
  album: album == null
      ? null
      : SwayveAlbumRef(
          title: album,
          id: albumId == null ? null : SwayveMediaId(pluginId, albumId),
        ),
  explicit: explicit,
  kind: kind,
  duration: duration,
  artwork: artwork == null ? null : SwayveImageRef(uri: artwork),
  availability: SwayveAvailability.streamOnly,
);

/// One artist's own page, as a plugin's `catalog` provider would describe it.
///
/// The thin/thick distinction `SwayveArtist` documents matters to the callers
/// of this: a listing mints an artist out of one tile and a lookup fetches
/// their page, so a test about shelves has to pass [sections] and a test about
/// a page with nothing on it has to be able to leave them out.
SwayveArtist fakePluginArtist({
  required String pluginId,
  required String value,
  String name = 'An Artist',
  Uri? image,
  Uri? banner,
  String? monthlyListenerLabel,
  String? subscriberLabel,
  String? playAll,
  String? startRadio,
  List<SwayveArtistSection> sections = const <SwayveArtistSection>[],
}) => SwayveArtist(
  id: SwayveMediaId(pluginId, value),
  name: name,
  image: image == null ? null : SwayveImageRef(uri: image),
  banner: banner == null ? null : SwayveImageRef(uri: banner),
  monthlyListenerLabel: monthlyListenerLabel,
  subscriberLabel: subscriberLabel,
  playAll: playAll == null ? null : SwayveMediaId(pluginId, playAll),
  startRadio: startRadio == null ? null : SwayveMediaId(pluginId, startRadio),
  sections: sections,
);

/// One release on an artist's page, as a shelf of tiles carries it — an id, a
/// title and a picture, and no track listing.
SwayveAlbum fakePluginRelease({
  required String pluginId,
  required String value,
  String title = 'A Record',
  String artist = 'An Artist',
  int? year,
}) => SwayveAlbum(
  id: SwayveMediaId(pluginId, value),
  title: title,
  artists: <SwayveArtistRef>[SwayveArtistRef(name: artist)],
  year: year,
);

/// One metadata candidate, as a plugin's `metadataSearch` provider would
/// describe it.
SwayveMetadataCandidate fakePluginMetadataCandidate({
  String? providerItemId,
  String title = 'A Song',
  List<String> artists = const <String>['An Artist'],
  String? album,
  int? year,
  Duration? duration,
  Uri? sourceUrl,
}) =>
    SwayveMetadataCandidate(
      providerItemId: providerItemId,
      title: title,
      artists: artists,
      album: album,
      year: year,
      duration: duration,
      sourceUrl: sourceUrl,
    );
