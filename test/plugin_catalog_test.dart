import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_cover_art.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_plugin.dart';

/// The reader for everything a plugin registered.
///
/// `PluginHostContext` held nine lists of providers and nothing ever read
/// them, which is why Explore answered "NO MATCHES" for a library that was
/// sitting right there. These are about what reading them now does: a plugin's
/// songs become library rows, a plugin becomes a library, and a plugin that
/// falls over does not take the search with it.
void main() {
  const alpha = 'app.example.plugins.alpha';
  const beta = 'app.example.plugins.beta';

  late AppDatabase db;
  late Directory tempRoot;
  late AppPaths paths;
  late LibraryStore library;
  late PluginManager manager;
  late PluginCatalog catalog;

  /// Waits for [condition] to hold, polling with real delays.
  ///
  /// [pumpEventQueue] drains microtasks and zero-length timers, which is
  /// enough for the async chains most tests here wait on. It is not enough
  /// for one that ends in real file I/O — writing a downloaded cover to disk
  /// — which completes on its own OS-driven schedule. This polls for that
  /// instead of guessing at how many rounds would be enough.
  Future<void> waitUntil(
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final DateTime deadline = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Condition not met within $timeout.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Starts a catalogue over whichever fake plugins [make] describes.
  ///
  /// [httpClient] is null by default, which leaves artwork downloads unable
  /// to succeed — every test that never puts a URL on a `fakePluginTrack` or
  /// in a `FakeArtworkProvider` never asks it to try. A test about the
  /// download itself passes one in.
  Future<void> start(
    Map<String, FakePlugin Function()> make, {
    http.Client? httpClient,
  }) async {
    manager = PluginManager(
      database: db,
      paths: paths,
      factories: FakePlugin.factories(make),
    );
    catalog = PluginCatalog(
      plugins: manager,
      database: db,
      library: library,
      paths: paths,
      httpClient: httpClient,
      // Never the real one. These are about what a plugin publishes, and a
      // suite that sent a request per release to a donated public service
      // every time it ran would be slow, rude, and green or red depending on
      // the network.
      coverArt: PluginCoverArt.disabled(),
    );
    await manager.restore();
  }

  setUp(() async {
    db = AppDatabase.openInMemory();
    tempRoot = Directory.systemTemp.createTempSync('swayve_plugin_catalog_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    library = LibraryStore(db)..reload();
    FakePlugin.built.clear();
  });

  tearDown(() {
    catalog.dispose();
    manager.dispose();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  group('a search reaches the plugins', () {
    test('results become library rows', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider(
        tracks: <SwayveTrack>[
          fakePluginTrack(pluginId: alpha, value: 'one', title: 'First Song'),
          fakePluginTrack(pluginId: alpha, value: 'two', title: 'Second Song'),
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });

      final outcome = await catalog.search('song');

      expect(outcome.trackIds, hasLength(2));
      expect(outcome.failures, isEmpty);
      expect(outcome.partial, isFalse);
      expect(
        library.allTracks.map((Track t) => t.title),
        containsAll(<String>['First Song', 'Second Song']),
        reason:
            'The whole point of filing them is that the ordinary search, '
            'the ordinary rows and the ordinary hearts find them without '
            'knowing plugins exist.',
      );
    });

    test('the local search finds them afterwards', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[
              fakePluginTrack(
                pluginId: alpha,
                value: 'one',
                title: 'Aster Vale',
              ),
            ],
          ),
        ),
      });

      await catalog.search('aster');

      expect(library.search('aster').tracks, hasLength(1));
    });

    test('only tracks are asked for', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });

      await catalog.search('anything');

      expect(search.queries.single.kinds, <SwayveSearchKind>{
        SwayveSearchKind.track,
      });
    });

    test('a blank query asks nobody', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });

      final outcome = await catalog.search('   ');

      expect(search.queries, isEmpty);
      expect(outcome.isEmpty, isTrue);
    });

    test('no plugins at all costs nothing', () async {
      await start(const <String, FakePlugin Function()>{});

      expect(await catalog.search('anything'), PluginSearchOutcome.empty);
    });
  });

  group('one plugin failing does not sink the search', () {
    test('the other plugin\'s results still arrive', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      installFakePlugin(db, id: beta, name: 'Beta');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            failure: const SwayvePluginUnavailableException('Alpha is down.'),
          ),
        ),
        beta: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[
              fakePluginTrack(pluginId: beta, value: 'one', title: 'Survivor'),
            ],
          ),
        ),
      });

      final outcome = await catalog.search('song');

      expect(outcome.trackIds, hasLength(1));
      expect(library.allTracks.single.title, 'Survivor');
    });

    test('the failure is named, in the plugin\'s own words', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            failure: const SwayvePluginUnavailableException('Alpha is down.'),
          ),
        ),
      });

      final outcome = await catalog.search('song');

      expect(outcome.failures.single.pluginName, 'Alpha');
      expect(outcome.failures.single.message, 'Alpha is down.');
      expect(
        outcome.partial,
        isTrue,
        reason:
            'An empty result and a source that could not look are '
            'different facts, and only one of them is "NO MATCHES".',
      );
    });

    test(
      'a plugin throwing something that is not an SDK error is contained',
      () async {
        installFakePlugin(db, id: alpha, name: 'Alpha');
        await start(<String, FakePlugin Function()>{
          alpha: () => FakePlugin(
            search: FakeSearchProvider(failure: StateError('boom')),
          ),
        });

        final outcome = await catalog.search('song');

        expect(outcome.failures, hasLength(1));
        expect(outcome.failures.single.message, contains('Alpha'));
      },
    );

    test('a plugin claiming partial results says so', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            partial: true,
            tracks: <SwayveTrack>[
              fakePluginTrack(pluginId: alpha, value: 'one'),
            ],
          ),
        ),
      });

      final outcome = await catalog.search('song');

      expect(outcome.trackIds, hasLength(1));
      expect(outcome.partial, isTrue);
      expect(outcome.failures, isEmpty);
    });
  });

  group('what a plugin is, as a library', () {
    test('an enabled plugin is one', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha', downloadable: true);
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: FakeSearchProvider()),
      });

      final libraries = catalog.libraries;

      expect(libraries, hasLength(1));
      expect(libraries.single.name, 'Alpha');
      expect(libraries.single.id, 'plugin:$alpha');
      expect(libraries.single.isPluginLibrary, isTrue);
      expect(libraries.single.pluginId, alpha);
      expect(libraries.single.isReachable, isTrue);
      expect(libraries.single.canDownload(), isTrue);
    });

    test('a stream-only plugin is described as one', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: FakeSearchProvider()),
      });

      final library_ = catalog.libraries.single;

      expect(library_.canStream(), isTrue);
      expect(
        library_.canDownload(),
        isFalse,
        reason:
            'Exactly the shape a shared library already has, so every row '
            'in the app already knows how to draw it.',
      );
    });

    test('a disabled plugin is not a library', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha', enabled: false);
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: FakeSearchProvider()),
      });

      expect(catalog.libraries, isEmpty);
    });

    test('it counts its own songs', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[
              fakePluginTrack(pluginId: alpha, value: 'one'),
              fakePluginTrack(pluginId: alpha, value: 'two'),
            ],
          ),
        ),
      });

      await catalog.search('song');

      expect(catalog.libraries.single.trackCount, 2);
    });
  });

  group('opening a plugin library asks it what it has', () {
    test('its catalogue becomes library rows', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          catalog: FakeCatalogProvider(
            pages: <List<SwayveTrack>>[
              <SwayveTrack>[
                fakePluginTrack(pluginId: alpha, value: 'one', title: 'Opener'),
                fakePluginTrack(pluginId: alpha, value: 'two', title: 'Closer'),
              ],
            ],
          ),
        ),
      });

      await catalog.browse(alpha);

      expect(
        library.allTracks.map((Track t) => t.title),
        containsAll(<String>['Opener', 'Closer']),
        reason:
            'Before this, the only thing that ever wrote a plugin row was '
            'a search — so a connected service with a full catalogue read as '
            '"0 songs" until somebody typed something.',
      );
      expect(catalog.libraries.single.trackCount, 2);
    });

    test('the rows carry the plugin as their library', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          catalog: FakeCatalogProvider(
            pages: <List<SwayveTrack>>[
              <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'one')],
            ],
          ),
        ),
      });

      await catalog.browse(alpha);

      expect(
        library.allTracks.single.originDeviceId,
        Track.originForPlugin(alpha),
        reason:
            'It is the stamp the library page filters on, so a browse that '
            'wrote anything else would fill the table and leave the page empty.',
      );
    });

    test('a second visit does not ask again', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final browse = FakeCatalogProvider(
        pages: <List<SwayveTrack>>[
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'one')],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.browse(alpha);
      await catalog.browse(alpha);

      expect(browse.requests, hasLength(1));
    });

    test('more is taken from where the last page stopped', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final browse = FakeCatalogProvider(
        pages: <List<SwayveTrack>>[
          <SwayveTrack>[
            fakePluginTrack(pluginId: alpha, value: 'one', title: 'First'),
          ],
          <SwayveTrack>[
            fakePluginTrack(pluginId: alpha, value: 'two', title: 'Second'),
          ],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.browse(alpha);
      expect(catalog.hasMore(alpha), isTrue);

      await catalog.browseMore(alpha);

      expect(browse.requests.last.cursor, '1');
      expect(library.allTracks, hasLength(2));
      expect(
        catalog.hasMore(alpha),
        isFalse,
        reason:
            'A provider at the end of its feed returns no cursor, and the '
            'SDK defines that as the end. The page stops offering more.',
      );
    });

    test('it asks for what is popular, not for a personalised feed', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final browse = FakeCatalogProvider(
        pages: <List<SwayveTrack>>[
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'one')],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.browse(alpha);

      expect(
        browse.requests.single.sort,
        SwayveSortOrder.popular,
        reason:
            'A chart is a fact about a lot of other people rather than a '
            'profile of this one — it needs no history, no identity and no '
            'account, which is what makes it the right front page here.',
      );
    });

    test('a source with no chart still fills its page', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      // Empty for the popular ask, then the catalogue for the plain one. The
      // shape of a service that lists music and ranks none of it.
      final browse = _SortedCatalogProvider(
        bySort: <SwayveSortOrder?, List<SwayveTrack>>{
          SwayveSortOrder.popular: const <SwayveTrack>[],
          null: <SwayveTrack>[
            fakePluginTrack(pluginId: alpha, value: 'one', title: 'Anything'),
          ],
        },
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.browse(alpha);

      expect(browse.sorts, <SwayveSortOrder?>[SwayveSortOrder.popular, null]);
      expect(
        library.allTracks.single.title,
        'Anything',
        reason:
            '"We asked the wrong question" is not something to make '
            'somebody read an empty screen over.',
      );
    });

    test('later pages continue the listing the first one came from', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final browse = _SortedCatalogProvider(
        bySort: <SwayveSortOrder?, List<SwayveTrack>>{
          SwayveSortOrder.popular: const <SwayveTrack>[],
          null: <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'one')],
        },
        pagesAvailable: 2,
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.browse(alpha);
      await catalog.browseMore(alpha);

      expect(
        browse.sorts.last,
        isNull,
        reason:
            'A cursor belongs to the listing that produced it. Continuing '
            'the default order with a request for the chart is asking one feed '
            'to carry on from another feed\'s bookmark.',
      );
    });

    test('a plugin with nothing to browse is asked nothing', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: FakeSearchProvider()),
      });

      await catalog.browse(alpha);

      expect(catalog.canBrowse(alpha), isFalse);
      expect(catalog.browseFailure(alpha), isNull);
      expect(
        library.allTracks,
        isEmpty,
        reason:
            'A service that only answers searches is a real shape, and it '
            'is not a failure — the page says so rather than showing an error.',
      );
    });

    test(
      'a failure is kept in the plugin\'s own words, and can be retried',
      () async {
        installFakePlugin(db, id: alpha, name: 'Alpha');
        final browse = FakeCatalogProvider(
          pages: <List<SwayveTrack>>[
            <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'one')],
          ],
          failure: const SwayvePluginUnavailableException('Alpha is down.'),
        );
        await start(<String, FakePlugin Function()>{
          alpha: () => FakePlugin(catalog: browse),
        });

        await catalog.browse(alpha);

        expect(catalog.browseFailure(alpha)!.message, 'Alpha is down.');
        expect(catalog.browseFailure(alpha)!.pluginName, 'Alpha');

        browse.failure = null;
        await catalog.browse(alpha);

        expect(
          catalog.browseFailure(alpha),
          isNull,
          reason:
              'A page that failed once must not become permanent — a phone '
              'that changed network mid-fetch is the ordinary case.',
        );
        expect(library.allTracks, hasLength(1));
      },
    );

    test('a plugin that is not running is not asked', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha', enabled: false);
      final browse = FakeCatalogProvider(
        pages: <List<SwayveTrack>>[
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'one')],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.browse(alpha);

      expect(browse.requests, isEmpty);
      expect(library.allTracks, isEmpty);
    });

    test(
      'switching a plugin off and on again re-reads its catalogue',
      () async {
        installFakePlugin(db, id: alpha, name: 'Alpha');
        await start(<String, FakePlugin Function()>{
          alpha: () => FakePlugin(
            catalog: FakeCatalogProvider(
              pages: <List<SwayveTrack>>[
                <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'one')],
              ],
            ),
          ),
        });
        await catalog.browse(alpha);
        expect(library.allTracks, hasLength(1));

        await manager.setEnabled(alpha, false);
        await manager.setEnabled(alpha, true);
        await catalog.browse(alpha);

        expect(
          library.allTracks,
          hasLength(1),
          reason:
              'The rows it left behind were dropped with it, so the mark '
              'saying "already asked" has to go with them or the library comes '
              'back permanently empty.',
        );
      },
    );
  });

  group('opening a plugin library retries any row still missing a cover', () {
    test('a row with no cover gets one from the artwork provider on the '
        'next visit', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final artwork = FakeArtworkProvider(
        images: <String, Uri>{'one': Uri.parse('https://example.com/one.jpg')},
      );
      final http.Client client = MockClient((http.Request request) async {
        if (request.url.toString() == 'https://example.com/one.jpg') {
          return http.Response.bytes(<int>[1, 2, 3], 200);
        }
        return http.Response('not found', 404);
      });
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          // No `artwork:` on the track itself — the same shape a row filed
          // before the plugin learned a fallback for it would have, or one
          // whose download simply failed the first time.
          catalog: FakeCatalogProvider(
            pages: <List<SwayveTrack>>[
              <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'one')],
            ],
          ),
          artwork: artwork,
        ),
      }, httpClient: client);

      await catalog.browse(alpha);
      await pumpEventQueue();
      expect(
        library.allTracks.single.artworkPath,
        isNull,
        reason:
            'The track itself carried no artwork, so the ordinary '
            'search/browse download path had nothing to fetch, and the row '
            'this call just inserted is not yet "a row missing its cover" — '
            'it is still being asked about by the page fetch that filed it.',
      );

      // The library page is opened again — the ordinary way a row that
      // missed its cover the first time gets read back at all.
      await catalog.browse(alpha);
      await waitUntil(() => library.allTracks.single.artworkPath != null);

      expect(
        artwork.asked,
        contains(const SwayveMediaId(alpha, 'one')),
        reason:
            '`SwayveArtworkProvider` is registered for exactly this — a '
            'lookup by id alone, with no search result or album page needed '
            'to carry an image along — and was never read before this.',
      );
      final String? path = library.allTracks.single.artworkPath;
      expect(path, isNotNull);
      expect(File(path!).existsSync(), isTrue);
    });

    test('a row that already has a cover is left alone', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final artwork = FakeArtworkProvider(
        images: <String, Uri>{'one': Uri.parse('https://example.com/one.jpg')},
      );
      final http.Client client = MockClient(
        (http.Request request) async =>
            http.Response.bytes(<int>[1, 2, 3], 200),
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          catalog: FakeCatalogProvider(
            pages: <List<SwayveTrack>>[
              <SwayveTrack>[
                fakePluginTrack(
                  pluginId: alpha,
                  value: 'one',
                  artwork: Uri.parse('https://example.com/already.jpg'),
                ),
              ],
            ],
          ),
          artwork: artwork,
        ),
      }, httpClient: client);

      await catalog.browse(alpha);
      await waitUntil(() => library.allTracks.single.artworkPath != null);

      await catalog.browse(alpha);
      await pumpEventQueue();

      expect(
        artwork.asked,
        isEmpty,
        reason:
            'A row that already has a cover is not "stuck", and asking '
            'the provider about it anyway would be a request the plugin '
            'never needed to answer.',
      );
    });
  });

  group('opening a release asks the source for it', () {
    /// A record whose songs credit different artists — the shape that used to
    /// come apart — with the release itself credited to neither.
    FakeCatalogProvider recordWithAGuest() {
      final tracks = <SwayveTrack>[
        fakePluginTrack(
          pluginId: alpha,
          value: 'one',
          title: 'Opener',
          artist: 'Aster Vale',
          album: 'Long Way Home',
          albumId: 'MPREb_1',
        ),
        fakePluginTrack(
          pluginId: alpha,
          value: 'two',
          title: 'The Duet',
          artist: 'Aster Vale, Someone Else',
          album: 'Long Way Home',
          albumId: 'MPREb_1',
          explicit: true,
        ),
      ];
      return FakeCatalogProvider(
        release: fakePluginAlbum(
          pluginId: alpha,
          value: 'MPREb_1',
          title: 'Long Way Home',
          artist: 'Aster Vale',
          tracks: tracks,
        ),
      );
    }

    test('its whole listing arrives, not just what was searched', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: recordWithAGuest()),
      });

      await catalog.openAlbum('swayve://$alpha/MPREb_1');

      expect(
        library.allTracks.map((Track t) => t.title),
        containsAll(<String>['Opener', 'The Duet']),
        reason:
            'A release published by a service is not derivable from the '
            'songs this phone happens to hold — it has to be asked for.',
      );
    });

    test('the whole record groups as one album', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: recordWithAGuest()),
      });

      await catalog.openAlbum('swayve://$alpha/MPREb_1');

      expect(
        library.allTracks.map((Track t) => t.albumKey).toSet(),
        hasLength(1),
        reason:
            'Grouping by the credited artist splits a record with a guest '
            'on it into several. The release id is what stops that.',
      );
      expect(library.albums, hasLength(1));
      expect(library.albums.single.tracks, hasLength(2));
    });

    test('the album is filed under the release\'s own artist', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: recordWithAGuest()),
      });

      await catalog.openAlbum('swayve://$alpha/MPREb_1');

      expect(
        library.allTracks.map((Track t) => t.albumArtist).toSet(),
        <String>{'Aster Vale'},
        reason:
            'The artist of a record is not the artist of each song on it. '
            'The duet credits its guest; the album does not.',
      );
      expect(
        library.allTracks.firstWhere((Track t) => t.title == 'The Duet').artist,
        'Aster Vale, Someone Else',
        reason:
            'The song keeps its own credit. Only the album-level one is '
            'taken from the release.',
      );
    });

    test('an explicit cut is marked as one', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: recordWithAGuest()),
      });

      await catalog.openAlbum('swayve://$alpha/MPREb_1');

      final byTitle = <String, Track>{
        for (final Track t in library.allTracks) t.title: t,
      };
      expect(byTitle['The Duet']!.explicit, isTrue);
      expect(
        byTitle['Opener']!.explicit,
        isFalse,
        reason:
            'Two cuts of a song are two recordings with two ids, and both '
            'are listed. Without this they are a duplicate the app appears to '
            'have drawn twice.',
      );
    });

    test('a second visit does not ask again', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final browse = recordWithAGuest();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.openAlbum('swayve://$alpha/MPREb_1');
      await catalog.openAlbum('swayve://$alpha/MPREb_1');

      expect(browse.lookups, hasLength(1));
    });

    test('a failure can be retried', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final browse = recordWithAGuest()
        ..failure = const SwayvePluginUnavailableException('Alpha is down.');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.openAlbum('swayve://$alpha/MPREb_1');
      expect(
        catalog.albumFailure('swayve://$alpha/MPREb_1')!.message,
        'Alpha is down.',
      );

      browse.failure = null;
      await catalog.openAlbum('swayve://$alpha/MPREb_1');

      expect(catalog.albumFailure('swayve://$alpha/MPREb_1'), isNull);
      expect(library.allTracks, hasLength(2));
    });

    test('an id no plugin minted asks nobody', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final browse = recordWithAGuest();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: browse),
      });

      await catalog.openAlbum('not a media id');
      await catalog.openAlbum('swayve://dev.someone.else/MPREb_1');

      expect(browse.lookups, isEmpty);
      expect(library.allTracks, isEmpty);
    });

    test(
      'a release no catalogue claims falls back to a playlist provider',
      () async {
        installFakePlugin(db, id: alpha, name: 'Alpha');
        final tracks = <SwayveTrack>[
          fakePluginTrack(
            pluginId: alpha,
            value: 'one',
            title: 'Song A',
            artist: 'Artist A',
          ),
          fakePluginTrack(
            pluginId: alpha,
            value: 'two',
            title: 'Song B',
            artist: 'Artist B',
          ),
        ];
        final playlist = FakePlaylistProvider(
          tracksById: <String, List<SwayveTrack>>{'PL1': tracks},
        );
        await start(<String, FakePlugin Function()>{
          alpha: () =>
              FakePlugin(catalog: FakeCatalogProvider(), playlist: playlist),
        });

        await catalog.openAlbum('swayve://$alpha/PL1');

        expect(
          playlist.lookups,
          hasLength(1),
          reason:
              'No catalogue provider claimed this as an album, so the '
              'playlist provider is the one plugins actually have for a plain '
              'set.',
        );
        expect(
          library.allTracks.map((Track t) => t.title),
          containsAll(<String>['Song A', 'Song B']),
        );
        expect(
          library.allTracks.map((Track t) => t.artist).toSet(),
          <String>{'Artist A', 'Artist B'},
          reason:
              'A playlist has no single artist to credit the whole page '
              'to, unlike an album — each row keeps its own rather than being '
              'filed under a blank or invented name.',
        );
      },
    );

    test(
      'a release a search already touched is completed, not duplicated',
      () async {
        installFakePlugin(db, id: alpha, name: 'Alpha');
        final browse = recordWithAGuest();
        await start(<String, FakePlugin Function()>{
          alpha: () => FakePlugin(
            catalog: browse,
            search: FakeSearchProvider(
              tracks: <SwayveTrack>[
                fakePluginTrack(
                  pluginId: alpha,
                  value: 'one',
                  title: 'Opener',
                  artist: 'Aster Vale',
                  album: 'Long Way Home',
                ),
              ],
            ),
          ),
        });

        // The row a search files carries no release id — the result named the
        // album without identifying it — so it groups the old way until the
        // release is opened.
        await catalog.search('opener');
        expect(library.allTracks, hasLength(1));

        await catalog.openAlbum('swayve://$alpha/MPREb_1');

        expect(
          library.allTracks,
          hasLength(2),
          reason:
              'The same song keyed by the same media id is one row, and the '
              'lookup fills in what the search could not say.',
        );
        expect(library.albums, hasLength(1));
      },
    );
  });

  group('opening an artist\'s activity asks their own plugin for it', () {
    String artistId(String pluginId) => SwayveMediaId(pluginId, 'artist-1').uri;

    test(
      'liked and reposted tracks both arrive and file as ordinary tracks',
      () async {
        installFakePlugin(db, id: alpha, name: 'Alpha');
        final activity = FakeArtistActivityProvider(
          likedPages: <List<SwayveTrack>>[
            <SwayveTrack>[
              fakePluginTrack(
                pluginId: alpha,
                value: 'liked-1',
                title: 'Liked One',
              ),
            ],
          ],
          repostedPages: <List<SwayveTrack>>[
            <SwayveTrack>[
              fakePluginTrack(
                pluginId: alpha,
                value: 'reposted-1',
                title: 'Reposted One',
              ),
            ],
          ],
        );
        await start(<String, FakePlugin Function()>{
          alpha: () => FakePlugin(artistActivity: activity),
        });

        await catalog.openArtistActivity(artistId(alpha));

        expect(
          library.allTracks.map((Track t) => t.title),
          containsAll(<String>['Liked One', 'Reposted One']),
        );
        expect(catalog.likedTrackIdsFor(artistId(alpha)), hasLength(1));
        expect(catalog.repostedTrackIdsFor(artistId(alpha)), hasLength(1));
      },
    );

    test('a second visit does not ask again', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final activity = FakeArtistActivityProvider(
        likedPages: <List<SwayveTrack>>[
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-1')],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(artistActivity: activity),
      });

      await catalog.openArtistActivity(artistId(alpha));
      await catalog.openArtistActivity(artistId(alpha));

      expect(activity.likedLookups, hasLength(1));
    });

    test('a failure can be retried', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final activity = FakeArtistActivityProvider()
        ..failure = const SwayvePluginUnavailableException('Alpha is down.');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(artistActivity: activity),
      });

      await catalog.openArtistActivity(artistId(alpha));
      expect(
        catalog.artistActivityFailure(artistId(alpha))!.message,
        'Alpha is down.',
      );

      activity.failure = null;
      activity.likedPages = <List<SwayveTrack>>[
        <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-1')],
      ];
      await catalog.openArtistActivity(artistId(alpha));

      expect(catalog.artistActivityFailure(artistId(alpha)), isNull);
      expect(catalog.likedTrackIdsFor(artistId(alpha)), hasLength(1));
    });

    test('an id no plugin minted asks nobody', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final activity = FakeArtistActivityProvider(
        likedPages: <List<SwayveTrack>>[
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-1')],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(artistActivity: activity),
      });

      await catalog.openArtistActivity('not a media id');
      await catalog.openArtistActivity(artistId('dev.someone.else'));

      expect(activity.likedLookups, isEmpty);
      expect(catalog.likedTrackIdsFor(artistId(alpha)), isEmpty);
    });

    test(
      'loading more takes the next page of just the feed asked for',
      () async {
        installFakePlugin(db, id: alpha, name: 'Alpha');
        final activity = FakeArtistActivityProvider(
          likedPages: <List<SwayveTrack>>[
            <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-1')],
            <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-2')],
          ],
          repostedPages: <List<SwayveTrack>>[
            <SwayveTrack>[
              fakePluginTrack(pluginId: alpha, value: 'reposted-1'),
            ],
          ],
        );
        await start(<String, FakePlugin Function()>{
          alpha: () => FakePlugin(artistActivity: activity),
        });

        await catalog.openArtistActivity(artistId(alpha));
        expect(
          catalog.hasMoreArtistActivity(artistId(alpha), reposts: false),
          isTrue,
        );
        expect(
          catalog.hasMoreArtistActivity(artistId(alpha), reposts: true),
          isFalse,
        );

        await catalog.loadMoreArtistActivity(artistId(alpha), reposts: false);

        expect(catalog.likedTrackIdsFor(artistId(alpha)), hasLength(2));
        expect(catalog.repostedTrackIdsFor(artistId(alpha)), hasLength(1));
        expect(
          activity.repostedLookups,
          hasLength(1),
          reason:
              'Asking to load more of the liked feed must not re-ask the '
              'reposted one.',
        );
      },
    );
  });

  group('switching a plugin off takes its music with it', () {
    test('its rows go', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      installFakePlugin(db, id: beta, name: 'Beta');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'a')],
          ),
        ),
        beta: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[fakePluginTrack(pluginId: beta, value: 'b')],
          ),
        ),
      });
      await catalog.search('song');
      expect(library.allTracks, hasLength(2));

      await manager.setEnabled(alpha, false);

      expect(library.allTracks, hasLength(1));
      expect(
        library.allTracks.single.pluginId,
        beta,
        reason:
            'Only the plugin that was switched off. A disabled plugin '
            'cannot resolve a source, so leaving its songs listed would leave '
            'rows that do nothing when tapped — but its neighbour is fine.',
      );
    });

    test('the like survives, and comes back with the music', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final tracks = <SwayveTrack>[
        fakePluginTrack(pluginId: alpha, value: 'a', title: 'Kept'),
      ];
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: FakeSearchProvider(tracks: tracks)),
      });
      await catalog.search('song');
      library.setLiked(library.allTracks.single.id, true);
      expect(library.likedTracks, hasLength(1));

      await manager.setEnabled(alpha, false);
      expect(library.allTracks, isEmpty);

      await manager.setEnabled(alpha, true);
      await catalog.search('song');

      expect(
        library.allTracks.single.liked,
        isTrue,
        reason:
            'Likes are keyed by content hash and the hash for a plugin '
            'item is derived from its media id, so switching the plugin back '
            'on mints the same hash. Somebody who turns a service off for a '
            'week gets their hearts back with it.',
      );
    });

    test('deleting a plugin evicts it too', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'a')],
          ),
        ),
      });
      await catalog.search('song');

      await manager.delete(alpha);

      expect(library.allTracks, isEmpty);
      expect(catalog.libraries, isEmpty);
    });
  });

  group('resolving playback', () {
    test('audio and video ask with opposite hints', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final stream = FakeStreamProvider();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'a')],
          ),
          stream: stream,
        ),
      });
      await catalog.search('song');
      final track = library.allTracks.single;

      await catalog.resolve(track, video: false);
      expect(stream.lastHints!.preferAudioOnly, isTrue);
      expect(stream.lastHints!.allowWebEmbed, isFalse);

      await catalog.resolve(track, video: true);
      expect(stream.lastHints!.preferAudioOnly, isFalse);
      expect(stream.lastHints!.allowWebEmbed, isTrue);
    });

    test('a source with no stated expiry is resolved once', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final stream = FakeStreamProvider();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'a')],
          ),
          stream: stream,
        ),
      });
      await catalog.search('song');
      final track = library.allTracks.single;

      await catalog.resolve(track, video: false);
      await catalog.resolve(track, video: false);

      expect(
        stream.resolutions,
        1,
        reason:
            'Starting a queue asks once to decide what belongs in it and '
            'again when the song comes round. Two round trips for one answer '
            'is a round trip nobody needed.',
      );
    });

    test('a failed source can be invalidated and asked for again', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final stream = FakeStreamProvider();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'a')],
          ),
          stream: stream,
        ),
      });
      await catalog.search('song');
      final track = library.allTracks.single;

      await catalog.resolve(track, video: false);
      catalog.invalidate(track);
      await catalog.resolve(track, video: false);

      expect(stream.resolutions, 2);
    });

    test('a plugin that is not running cannot be asked', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'a')],
          ),
          stream: FakeStreamProvider(),
        ),
      });
      await catalog.search('song');
      final track = library.allTracks.single;
      await manager.setEnabled(alpha, false);

      await expectLater(
        catalog.resolve(track, video: false),
        throwsA(isA<SwayvePluginUnavailableException>()),
      );
    });

    test('a plugin with no stream provider says so plainly', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'a')],
          ),
        ),
      });
      await catalog.search('song');

      await expectLater(
        catalog.resolve(library.allTracks.single, video: false),
        throwsA(isA<SwayvePluginUnsupportedException>()),
      );
    });
  });

  test('plugins left enabled are started again after a cold launch', () async {
    installFakePlugin(db, id: alpha, name: 'Alpha');

    // A fresh manager over the same database is what a relaunch is.
    await start(<String, FakePlugin Function()>{
      alpha: () => FakePlugin(search: FakeSearchProvider()),
    });

    expect(
      manager.isActive(alpha),
      isTrue,
      reason:
          'Before restore() existed, an installed plugin was a database '
          'row and nothing else after a restart: it read as switched on, '
          'supplied no results, and played nothing.',
    );
  });

  group('a search is paged rather than capped', () {
    /// A plugin whose answer runs to three pages of two songs each.
    Future<FakeSearchProvider> threePages() async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider(
        pages: <List<SwayveTrack>>[
          <SwayveTrack>[
            fakePluginTrack(pluginId: alpha, value: 'a1', title: 'Beat One'),
            fakePluginTrack(pluginId: alpha, value: 'a2', title: 'Beat Two'),
          ],
          <SwayveTrack>[
            fakePluginTrack(pluginId: alpha, value: 'a3', title: 'Beat Three'),
            fakePluginTrack(pluginId: alpha, value: 'a4', title: 'Beat Four'),
          ],
          <SwayveTrack>[
            fakePluginTrack(pluginId: alpha, value: 'a5', title: 'Beat Five'),
          ],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });
      return search;
    }

    test('the first page says there is more', () async {
      await threePages();

      await catalog.search('beat');

      expect(library.search('beat').tracks, hasLength(2));
      expect(
        catalog.hasMoreResults,
        isTrue,
        reason:
            'The provider handed back a cursor. Nothing used to read it, '
            'so twenty results per plugin was the end of the answer however '
            'much the service still had.',
      );
    });

    test('asking for more adds to what is already there', () async {
      await threePages();
      await catalog.search('beat');

      await catalog.searchMore();

      expect(
        library.search('beat').tracks.map((Track t) => t.title),
        containsAll(<String>[
          'Beat One',
          'Beat Two',
          'Beat Three',
          'Beat Four',
        ]),
        reason:
            'A page is added to the answer, not swapped for it. Replacing '
            'would move the rows out from under somebody mid-scroll.',
      );
    });

    test('it stops when the provider stops', () async {
      await threePages();
      await catalog.search('beat');
      await catalog.searchMore();
      await catalog.searchMore();

      expect(library.search('beat').tracks, hasLength(5));
      expect(
        catalog.hasMoreResults,
        isFalse,
        reason:
            'The last page carries no cursor, which is the SDK\'s way of '
            'saying that was all of it. A host that kept asking would restart '
            'the shelf and file the first page again as though it were new.',
      );
    });

    test('a further page is not asked for once it has ended', () async {
      final search = await threePages();
      await catalog.search('beat');
      await catalog.searchMore();
      await catalog.searchMore();
      final asked = search.queries.length;

      await catalog.searchMore();

      expect(search.queries, hasLength(asked));
    });

    test('each page resumes from the cursor the last one gave', () async {
      final search = await threePages();
      await catalog.search('beat');
      await catalog.searchMore();

      expect(search.queries.first.cursor, isNull);
      expect(
        search.queries[1].cursor,
        isNotNull,
        reason:
            'A continuation belongs to the provider that issued it. Asking '
            'again with no cursor would hand back the first page a second '
            'time, as though those songs were new.',
      );
    });

    test('a new query forgets where the last one had got to', () async {
      final search = await threePages();
      await catalog.search('beat');
      await catalog.searchMore();

      await catalog.search('something else');

      expect(
        search.queries.last.cursor,
        isNull,
        reason:
            'A cursor bookmarks one answer. Carrying it into a different '
            'question would resume a search nobody is running.',
      );
    });

    test('nothing to page is not something to ask about', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider(
        tracks: <SwayveTrack>[
          fakePluginTrack(pluginId: alpha, value: 'one', title: 'Only Song'),
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });

      await catalog.search('song');
      expect(catalog.hasMoreResults, isFalse);

      await catalog.searchMore();
      expect(
        search.queries,
        hasLength(1),
        reason:
            'A provider that cannot page returns no cursor, and a host '
            'that asked anyway would be re-running the same search for the '
            'same results on every scroll.',
      );
    });
  });

  /// Putting right what a MusicBrainz sweep did to these rows.
  ///
  /// For a while a plugin search also looked the release up in MusicBrainz and
  /// wrote its answer over the rows — and because a single carries no album,
  /// the query went out as the `Unknown album` placeholder and matched a real
  /// release of that name at full confidence. Correctly credited songs ended up
  /// under a stranger's name.
  ///
  /// The write went into the track table rather than the corrections overlay,
  /// so there is nothing to revert and no marker saying which rows were hit.
  /// Re-asking the plugin is the repair: the service is the authority for its
  /// own catalogue, so its answer is not a guess at the original values, it is
  /// them.
  group('repairing what a lookup wrote over a plugin', () {
    const releaseId = 'MPREb_repair';
    final String releaseUri = 'swayve://$alpha/$releaseId';

    FakeCatalogProvider theRecord() {
      final tracks = <SwayveTrack>[
        fakePluginTrack(
          pluginId: alpha,
          value: 'one',
          title: 'Opener',
          artist: 'Aster Vale',
          album: 'Long Way Home',
          albumId: releaseId,
        ),
        fakePluginTrack(
          pluginId: alpha,
          value: 'two',
          title: 'The Closer',
          artist: 'Aster Vale',
          album: 'Long Way Home',
          albumId: releaseId,
        ),
      ];
      return FakeCatalogProvider(
        release: fakePluginAlbum(
          pluginId: alpha,
          value: releaseId,
          title: 'Long Way Home',
          artist: 'Aster Vale',
          tracks: tracks,
        ),
      );
    }

    /// Files the record honestly, then does to it exactly what the lookup did:
    /// one wrong release's title and credit over every row, and a title from
    /// its listing over the songs it thought it had placed.
    Future<FakeCatalogProvider> damaged() async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final provider = theRecord();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: provider),
      });
      await catalog.openAlbum(releaseUri);

      db.upsertTracks(<Track>[
        for (final Track row in db.tracksFromAlbum(releaseUri))
          row.copyWith(
            artist: 'Hat Melter',
            albumArtist: 'Hat Melter',
            album: 'Unknown Album',
            title: 'Some Other Song',
            year: 1997,
          ),
      ]);
      library.reload();
      return provider;
    }

    test('the service\'s own words come back', () async {
      await damaged();
      expect(
        library.allTracks.map((Track t) => t.artist).toSet(),
        <String>{'Hat Melter'},
        reason: 'The damage this repairs, reproduced.',
      );

      final MetadataRepairOutcome outcome =
          await catalog.repairPluginMetadata();

      expect(
        library.allTracks.map((Track t) => t.artist).toSet(),
        <String>{'Aster Vale'},
      );
      expect(
        library.allTracks.map((Track t) => t.albumArtist).toSet(),
        <String>{'Aster Vale'},
      );
      expect(
        library.allTracks.map((Track t) => t.album).toSet(),
        <String>{'Long Way Home'},
      );
      expect(
        library.allTracks.map((Track t) => t.title),
        containsAll(<String>['Opener', 'The Closer']),
      );
      expect(outcome.tracksRepaired, 2);
      expect(outcome.releasesAnswered, 1);
      expect(outcome.isComplete, isTrue);
    });

    test('nothing a person would notice losing is lost', () async {
      await damaged();

      // The things a repair must not cost: a downloaded file, the plays it has
      // had, the heart on it, and the day it arrived. Each is written through
      // the path that actually owns it — `upsertTracks` has no column for a
      // like and deliberately does not update `play_count`, so setting either
      // through a `Track` would prove nothing about the repair.
      final Track before = library.allTracks.first;
      final DateTime added = before.dateAdded;
      db.upsertTracks(<Track>[
        before.copyWith(
          localPath: '/downloads/opener.m4a',
          syncState: SyncState.downloaded,
        ),
      ]);
      db.markPlayed(before.id, DateTime(2026, 3, 4));
      db.setLiked(before.hash, true);
      library.reload();

      await catalog.repairPluginMetadata();

      final Track after = library.trackById(before.id)!;
      expect(after.title, 'Opener', reason: 'The repair did happen.');
      expect(after.localPath, '/downloads/opener.m4a');
      expect(after.syncState, SyncState.downloaded);
      expect(after.playCount, 1);
      expect(after.liked, isTrue);
      expect(
        after.dateAdded,
        added,
        reason:
            '"Recently added" sorts by it, so a repair that restamped every '
            'row would reshuffle a library it was supposed to be fixing.',
      );
    });

    test('a library that was never damaged is left entirely alone', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: theRecord()),
      });
      await catalog.openAlbum(releaseUri);

      final MetadataRepairOutcome outcome =
          await catalog.repairPluginMetadata();

      expect(
        outcome.tracksRepaired,
        0,
        reason:
            'The plugin re-describes the record identically, so there is '
            'nothing to report. A repair that counted every row it wrote '
            'would claim to have fixed a library that was already right.',
      );
      expect(outcome.releasesAnswered, 1);
      expect(outcome.isComplete, isTrue);
    });

    test('a release the service no longer holds is not guessed at', () async {
      final FakeCatalogProvider provider = await damaged();
      // Taken down between the damage and the repair.
      provider.release = null;

      final MetadataRepairOutcome outcome =
          await catalog.repairPluginMetadata();

      expect(outcome.releasesAnswered, 0);
      expect(outcome.releasesUnanswered, 1);
      expect(outcome.isComplete, isFalse);
      expect(
        library.allTracks.map((Track t) => t.artist).toSet(),
        <String>{'Hat Melter'},
        reason:
            'Still wrong, and deliberately so: an empty answer is not a '
            'correction, and blanking the rows would be worse than leaving '
            'them for a run that can reach the record.',
      );
    });

    test('rows whose plugin is not running are reported, not repaired',
        () async {
      await damaged();

      // Switching a plugin off drops its rows — except the downloaded ones,
      // which survive because the audio is on this device and still plays.
      // Those are exactly the rows a repair cannot reach and must not pretend
      // to have fixed: their only authority is a plugin that is not running.
      final Track kept = library.allTracks.first;
      db.upsertTracks(<Track>[
        kept.copyWith(
          localPath: '/downloads/opener.m4a',
          syncState: SyncState.downloaded,
        ),
      ]);
      library.reload();
      await manager.setEnabled(alpha, false);

      expect(
        library.allTracks.map((Track t) => t.id),
        <String>[kept.id],
        reason: 'The downloaded row outlived the plugin, as it should.',
      );

      final MetadataRepairOutcome outcome =
          await catalog.repairPluginMetadata();

      expect(outcome.releasesAsked, 0);
      expect(outcome.tracksRepaired, 0);
      expect(outcome.unreachableRows, 1);
      expect(outcome.unreachablePlugins, <String>['Alpha']);
      expect(
        outcome.isComplete,
        isFalse,
        reason:
            'There is a next step — switch the plugin on and run it again — '
            'and a repair that reported itself complete would hide it.',
      );
      expect(
        library.trackById(kept.id)!.artist,
        'Hat Melter',
        reason: 'Still wrong, and honestly reported as such.',
      );
    });

    test('a wrongly matched sleeve is dropped, a plugin cover is not',
        () async {
      await damaged();

      final List<Track> rows = library.allTracks.toList();
      final String sleeve = paths.artworkFile('${sleevePrefix}deadbeef');
      final String own = paths.artworkFile('plugin-abc-123');
      db.upsertTracks(<Track>[
        rows[0].copyWith(artworkPath: sleeve),
        rows[1].copyWith(artworkPath: own),
      ]);
      library.reload();

      final MetadataRepairOutcome outcome =
          await catalog.repairPluginMetadata();

      expect(outcome.sleevesDropped, 1);
      expect(
        library.trackById(rows[0].id)!.artworkPath,
        isNull,
        reason:
            'A sleeve found for a release matched off a placeholder is a '
            'picture of the wrong record, and nothing would ever replace it.',
      );
      expect(
        library.trackById(rows[1].id)!.artworkPath,
        own,
        reason: "The plugin's own artwork was never in question.",
      );
    });

    test('a plan states its cost before anything is spent', () async {
      await damaged();

      final MetadataRepairPlan plan = catalog.planRepair();
      expect(plan.releases, hasLength(1));
      expect(plan.trackCount, 2);
      expect(plan.unreachableRows, 0);
      expect(plan.isEmpty, isFalse);
    });

    test('a song filed under no release is not in the plan', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            pages: <List<SwayveTrack>>[
              <SwayveTrack>[
                // A single: the service named no release, so nothing ever
                // wrote a lookup's answer to it and no lookup can put it back.
                fakePluginTrack(
                  pluginId: alpha,
                  value: 'loose',
                  title: 'A Single',
                  album: null,
                ),
              ],
            ],
          ),
        ),
      });
      await catalog.search('single');

      expect(library.allTracks, isNotEmpty);
      expect(catalog.planRepair().isEmpty, isTrue);
    });
  });
}

/// A catalogue whose answer depends on the ordering it was asked for.
///
/// [FakeCatalogProvider] answers the same pages whatever the sort, which is
/// the right default for tests about paging and about failure. These tests are
/// about the ordering itself, so this one keys its answer on it.
final class _SortedCatalogProvider implements SwayveCatalogProvider {
  _SortedCatalogProvider({required this.bySort, this.pagesAvailable = 1});

  /// What to answer for each ordering. A sort with no entry answers nothing.
  final Map<SwayveSortOrder?, List<SwayveTrack>> bySort;

  /// How many pages the listing runs to, so paging can be exercised.
  final int pagesAvailable;

  /// The ordering of every request, in order.
  final List<SwayveSortOrder?> sorts = <SwayveSortOrder?>[];

  @override
  Future<SwayvePage<SwayveTrack>> tracks(
    SwayveBrowseRequest request, {
    SwayveCancellationToken? cancel,
  }) async {
    sorts.add(request.sort);
    final int index = int.tryParse(request.cursor ?? '0') ?? 0;
    return SwayvePage<SwayveTrack>(
      items: bySort[request.sort] ?? const <SwayveTrack>[],
      cursor: index + 1 < pagesAvailable ? '${index + 1}' : null,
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
  }) async => null;

  @override
  Future<SwayveArtist?> artist(
    SwayveMediaId id, {
    SwayveCancellationToken? cancel,
  }) async => null;
}
