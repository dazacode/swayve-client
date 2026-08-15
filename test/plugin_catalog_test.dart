import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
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
        reason: 'The whole point of filing them is that the ordinary search, '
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
        reason: 'An empty result and a source that could not look are '
            'different facts, and only one of them is "NO MATCHES".',
      );
    });

    test('a plugin throwing something that is not an SDK error is contained',
        () async {
      installFakePlugin(db, id: alpha, name: 'Alpha');
      await start(<String, FakePlugin Function()>{
        alpha: () =>
            FakePlugin(search: FakeSearchProvider(failure: StateError('boom'))),
      });

      final outcome = await catalog.search('song');

      expect(outcome.failures, hasLength(1));
      expect(outcome.failures.single.message, contains('Alpha'));
    });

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
        reason: 'Exactly the shape a shared library already has, so every row '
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
        reason: 'Only the plugin that was switched off. A disabled plugin '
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
        reason: 'Likes are keyed by content hash and the hash for a plugin '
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
        reason: 'Starting a queue asks once to decide what belongs in it and '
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
      reason: 'Before restore() existed, an installed plugin was a database '
          'row and nothing else after a restart: it read as switched on, '
          'supplied no results, and played nothing.',
    );
  });
}
