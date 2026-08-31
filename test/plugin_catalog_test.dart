import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/collections.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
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

  /// Starts a catalogue over whichever fake plugins [make] describes.
  Future<void> start(Map<String, FakePlugin Function()> make) async {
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

    test('the failure is named, in the host\'s words rather than the '
        "plugin's", () async {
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
      expect(
        outcome.failures.single.message,
        "Alpha isn't answering right now. Try again in a moment.",
        reason:
            'The SDK documents its own message as developer-facing — the '
            'host writes the copy, keyed off the stable code.',
      );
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
        expect(outcome.failures.single.message, 'Alpha could not be reached.');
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

      expect(
        browse.requests,
        hasLength(2),
        reason:
            'One for the popular/trending page and one for the real '
            'new-releases feed, each asked once per session — a second '
            'visit re-asks neither.',
      );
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
        browse.requests.map((r) => r.sort),
        <SwayveSortOrder?>[SwayveSortOrder.popular, SwayveSortOrder.recent],
        reason:
            'A chart is a fact about a lot of other people rather than a '
            'profile of this one — it needs no history, no identity and no '
            'account, which is what makes it the right front page here. The '
            'new-releases feed is asked for separately, under its own name, '
            'rather than folded under the chart or its fallback.',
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

      expect(browse.sorts, <SwayveSortOrder?>[
        SwayveSortOrder.popular,
        null,
        SwayveSortOrder.recent,
      ]);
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

    test('a failure is written for a reader, and can be retried', () async {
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

      expect(
        catalog.browseFailure(alpha)!.message,
        "Alpha isn't answering right now. Try again in a moment.",
      );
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
    });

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
        "Alpha isn't answering right now. Try again in a moment.",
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

  group('opening an artist asks their own plugin for their page', () {
    const artistId = 'swayve://$alpha/UCaster';

    /// An artist page with the two shelves that behave differently: songs,
    /// which become library rows, and releases, which cannot.
    FakeCatalogProvider pageWithShelves() => FakeCatalogProvider(
      performer: fakePluginArtist(
        pluginId: alpha,
        value: 'UCaster',
        name: 'Aster Vale',
        monthlyListenerLabel: '1.2M monthly listeners',
        subscriberLabel: '84.3K subscribers',
        startRadio: 'RDEMaster',
        sections: <SwayveArtistSection>[
          SwayveArtistSection(
            kind: SwayveArtistSectionKind.topSongs,
            title: 'Songs',
            tracks: <SwayveTrack>[
              fakePluginTrack(
                pluginId: alpha,
                value: 'biggest',
                title: 'The Biggest One',
                artist: 'Aster Vale',
              ),
              fakePluginTrack(
                pluginId: alpha,
                value: 'second',
                title: 'The Second Biggest',
                artist: 'Aster Vale',
              ),
            ],
          ),
          SwayveArtistSection(
            kind: SwayveArtistSectionKind.albums,
            title: 'Albums',
            albums: <SwayveAlbum>[
              fakePluginRelease(
                pluginId: alpha,
                value: 'MPREb_1',
                title: 'Long Way Home',
                artist: 'Aster Vale',
                year: 2023,
              ),
            ],
          ),
        ],
      ),
    );

    test('the page the service publishes arrives whole', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: pageWithShelves()),
      });

      await catalog.openArtist(artistId);

      final PluginArtist? detail = catalog.artistDetail(artistId);
      expect(detail, isNotNull);
      expect(detail!.artist.monthlyListenerLabel, '1.2M monthly listeners');
      expect(detail.artist.subscriberLabel, '84.3K subscribers');
      expect(
        detail.shelves.map((PluginArtistShelf s) => s.kind),
        <SwayveArtistSectionKind>[
          SwayveArtistSectionKind.topSongs,
          SwayveArtistSectionKind.albums,
        ],
        reason:
            'Shelf order is editorial. A service leads with the songs '
            'somebody came for, and re-sorting throws that judgement away.',
      );
    });

    test('a top-songs shelf becomes ordinary library rows', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: pageWithShelves()),
      });

      await catalog.openArtist(artistId);

      expect(
        library.allTracks.map((Track t) => t.title),
        containsAll(<String>['The Biggest One', 'The Second Biggest']),
        reason:
            'Every list in this app plays a Track off LibraryStore. A shelf '
            'of songs that were never filed is a shelf nothing can draw.',
      );
      final PluginArtistShelf songs = catalog
          .artistDetail(artistId)!
          .shelves
          .first;
      expect(songs.trackIds, <String>[
        'swayve://$alpha/biggest',
        'swayve://$alpha/second',
      ], reason: 'The order is the ranking and must survive the round trip.');
    });

    test('releases are carried without being filed', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: pageWithShelves()),
      });

      await catalog.openArtist(artistId);

      final PluginArtistShelf releases = catalog
          .artistDetail(artistId)!
          .shelves
          .last;
      expect(releases.albums.single.title, 'Long Way Home');
      expect(
        library.albums.where((Album a) => a.name == 'Long Way Home'),
        isEmpty,
        reason:
            'A release on a shelf carries no track listing, so there is '
            'nothing to file. Its page asks for one when it is opened.',
      );
    });

    test('the page is fetched once per session', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final FakeCatalogProvider provider = pageWithShelves();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: provider),
      });

      await catalog.openArtist(artistId);
      await catalog.openArtist(artistId);

      expect(
        provider.artistLookups,
        hasLength(1),
        reason:
            'Reopening an artist must not re-ask a page that has not '
            'changed — the same contract browse and openAlbum work to.',
      );
    });

    test('a failure is not remembered as an answer', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final FakeCatalogProvider provider = FakeCatalogProvider(
        artistFailure: const SwayvePluginUnavailableException('offline'),
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: provider),
      });

      await catalog.openArtist(artistId);
      expect(catalog.artistFailure(artistId), isNotNull);

      provider
        ..artistFailure = null
        ..performer = fakePluginArtist(
          pluginId: alpha,
          value: 'UCaster',
          name: 'Aster Vale',
        );
      await catalog.openArtist(artistId);

      expect(
        catalog.artistDetail(artistId),
        isNotNull,
        reason:
            'A plugin that threw has told us nothing about this artist. '
            'Caching that as "no page" is what made a fixed credential need '
            'an app restart, and the same rule applies here.',
      );
      expect(catalog.artistFailure(artistId), isNull);
    });

    test('an artist the plugin does not know is asked about once', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final FakeCatalogProvider provider = FakeCatalogProvider();
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(catalog: provider),
      });

      await catalog.openArtist(artistId);
      await catalog.openArtist(artistId);

      expect(catalog.artistDetail(artistId), isNull);
      expect(
        provider.artistLookups,
        hasLength(1),
        reason:
            'A genuine null is an answer, unlike a failure, and is worth '
            'remembering.',
      );
    });

    test('a plugin with no catalogue is not asked at all', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: FakeSearchProvider()),
      });

      await catalog.openArtist(artistId);

      expect(catalog.artistDetail(artistId), isNull);
      expect(catalog.isOpeningArtist(artistId), isFalse);
    });

    test('an id nothing running published is ignored', () async {
      await start(const <String, FakePlugin Function()>{});

      await catalog.openArtist('swayve://$beta/UCnobody');

      expect(catalog.artistDetail('swayve://$beta/UCnobody'), isNull);
    });
  });

  group('a blank-artist single is refreshed rather than left wrong', () {
    test('a fresh name from the plugin replaces the blank one', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider(
        tracks: <SwayveTrack>[
          fakePluginTrack(
            pluginId: alpha,
            value: 'one',
            title: 'Some Song',
            artist: '',
          ),
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });

      // A row filed with a blank artist — a fetch that could not name one at
      // the time, the same shape a stale cache leaves behind.
      await catalog.search('some song');
      final stale = library.trackById('swayve://$alpha/one')!;
      expect(stale.artist, isEmpty);

      // The plugin can now name the song. A fresh search would find that on
      // its own; the point of this method is that reopening the track does
      // too, without anybody typing the query again.
      search.tracks = <SwayveTrack>[
        fakePluginTrack(
          pluginId: alpha,
          value: 'one',
          title: 'Some Song',
          artist: 'Aster Vale',
        ),
      ];
      await catalog.refreshIfBlankArtist(stale);

      expect(library.trackById('swayve://$alpha/one')!.artist, 'Aster Vale');
      expect(search.queries.last.text, 'Some Song');
    });

    test('a track that already has an artist is never asked about', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider(
        tracks: <SwayveTrack>[
          fakePluginTrack(
            pluginId: alpha,
            value: 'one',
            title: 'Some Song',
            artist: 'Aster Vale',
          ),
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });

      await catalog.search('some song');
      final named = library.trackById('swayve://$alpha/one')!;
      search.queries.clear();

      await catalog.refreshIfBlankArtist(named);

      expect(
        search.queries,
        isEmpty,
        reason:
            'A track this app already has a name for has nothing to correct, '
            'and asking anyway would be a search on every row a plugin ever '
            'described.',
      );
    });

    test('a second visit does not ask again', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider(
        tracks: <SwayveTrack>[
          fakePluginTrack(
            pluginId: alpha,
            value: 'one',
            title: 'Some Song',
            artist: '',
          ),
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });

      await catalog.search('some song');
      final stale = library.trackById('swayve://$alpha/one')!;
      search.queries.clear();

      await catalog.refreshIfBlankArtist(stale);
      await catalog.refreshIfBlankArtist(stale);

      expect(
        search.queries,
        hasLength(1),
        reason:
            'A row that stays wrong after one honest attempt would otherwise '
            'be searched again on every visit to its page.',
      );
    });

    test('no match found leaves the row exactly as it was', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final search = FakeSearchProvider(
        tracks: <SwayveTrack>[
          fakePluginTrack(
            pluginId: alpha,
            value: 'one',
            title: 'Some Song',
            artist: '',
          ),
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(search: search),
      });

      await catalog.search('some song');
      final stale = library.trackById('swayve://$alpha/one')!;

      search.tracks = const <SwayveTrack>[];
      await catalog.refreshIfBlankArtist(stale);

      expect(library.trackById('swayve://$alpha/one')!.artist, isEmpty);
    });
  });

  group('a track naming no release groups under nothing shared', () {
    test('two unrelated singles by the same artist stay two albums', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[
              fakePluginTrack(
                pluginId: alpha,
                value: 'one',
                title: 'A Video Upload',
                artist: 'Aster Vale',
                album: null,
                kind: SwayveTrackKind.video,
              ),
              fakePluginTrack(
                pluginId: alpha,
                value: 'two',
                title: 'A Different Video',
                artist: 'Aster Vale',
                album: null,
                kind: SwayveTrackKind.video,
              ),
            ],
          ),
        ),
      });

      await catalog.search('aster vale');

      expect(
        library.albums,
        hasLength(2),
        reason:
            'Neither video named a release, so `Track.albumKey` cannot '
            'tell them apart by anything the source said — grouping them '
            'under the artist alone would fold every unrelated upload this '
            'artist has ever had turn up in a search into one "album", and '
            'opening it would open both.',
      );
      expect(
        library
            .albumByKey(Track.albumKeyForTrack(SwayveMediaId(alpha, 'one').uri))
            ?.tracks
            .map((t) => t.title),
        <String>['A Video Upload'],
      );
    });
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
        "Alpha isn't answering right now. Try again in a moment.",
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

  group('syncing a plugin\'s own liked songs', () {
    test('files the tracks and remembers their ids', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final provider = FakeLibraryProvider(
        likedPages: <List<SwayveTrack>>[
          <SwayveTrack>[
            fakePluginTrack(
              pluginId: alpha,
              value: 'liked-1',
              title: 'Liked One',
            ),
          ],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(library: provider),
      });

      await catalog.syncLikedSongs(alpha);

      expect(
        library.allTracks.map((Track t) => t.title),
        contains('Liked One'),
      );
      expect(catalog.likedSongsTrackIds(alpha), hasLength(1));
      expect(catalog.likedSongsSyncFailure(alpha), isNull);
    });

    test('a second call does not ask again', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final provider = FakeLibraryProvider(
        likedPages: <List<SwayveTrack>>[
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-1')],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(library: provider),
      });

      await catalog.syncLikedSongs(alpha);
      await catalog.syncLikedSongs(alpha);

      expect(provider.calls, 1);
    });

    test('syncLikedSongs pages through everything itself, not just the first '
        'page', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final provider = FakeLibraryProvider(
        likedPages: <List<SwayveTrack>>[
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-1')],
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-2')],
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-3')],
        ],
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(library: provider),
      });

      await catalog.syncLikedSongs(alpha);

      expect(catalog.likedSongsTrackIds(alpha), hasLength(3));
      expect(catalog.hasMoreLikedSongs(alpha), isFalse);
      expect(provider.calls, 3);
    });

    test('a failure partway through leaves what was already fetched, and '
        'Load more resumes rather than restarts', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final provider = FakeLibraryProvider(
        likedPages: <List<SwayveTrack>>[
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-1')],
          <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-2')],
        ],
        failAtPage: 1,
      );
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(library: provider),
      });

      await catalog.syncLikedSongs(alpha);

      expect(catalog.likedSongsTrackIds(alpha), hasLength(1));
      expect(catalog.hasMoreLikedSongs(alpha), isTrue);
      expect(catalog.likedSongsSyncFailure(alpha), isNotNull);

      provider.failAtPage = null;
      await catalog.syncMoreLikedSongs(alpha);

      expect(catalog.likedSongsTrackIds(alpha), hasLength(2));
      expect(catalog.hasMoreLikedSongs(alpha), isFalse);
      expect(catalog.likedSongsSyncFailure(alpha), isNull);
    });

    test('a failure can be retried', () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      final provider = FakeLibraryProvider()
        ..failure = const SwayvePluginUnavailableException('Alpha is down.');
      await start(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(library: provider),
      });

      await catalog.syncLikedSongs(alpha);
      expect(
        catalog.likedSongsSyncFailure(alpha)!.message,
        "Alpha isn't answering right now. Try again in a moment.",
      );

      provider.failure = null;
      provider.likedPages = <List<SwayveTrack>>[
        <SwayveTrack>[fakePluginTrack(pluginId: alpha, value: 'liked-1')],
      ];
      await catalog.resyncLikedSongs(alpha);

      expect(catalog.likedSongsSyncFailure(alpha), isNull);
      expect(catalog.likedSongsTrackIds(alpha), hasLength(1));
    });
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
