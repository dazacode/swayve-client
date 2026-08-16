import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_catalog.dart';
import 'package:music_sync/core/plugins/plugin_cover_art.dart';
import 'package:music_sync/core/plugins/plugin_downloader.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_http.dart';
import 'support/fake_plugin.dart';

/// Keeping a plugin's music, and refusing to when it was never offered.
///
/// The SDK is emphatic that streamable, downloadable and on-device are three
/// independent facts, and that a host reads the resolved source as well as the
/// manifest. Getting this wrong is not a bug in the ordinary sense — it is the
/// app quietly exceeding terms a service set — so the refusals matter at least
/// as much as the transfer.
void main() {
  const alpha = 'app.example.plugins.alpha';

  late AppDatabase db;
  late Directory tempRoot;
  late AppPaths paths;
  late LibraryStore library;
  late PluginManager manager;
  late PluginCatalog catalog;
  late FakeHttpClient http;
  late PluginDownloader downloader;

  Future<Track> start({
    required bool manifestAllows,
    SwayvePlayableSource? source,
  }) async {
    installFakePlugin(
      db,
      id: alpha,
      name: 'Alpha',
      downloadable: manifestAllows,
    );
    manager = PluginManager(
      database: db,
      paths: paths,
      factories: FakePlugin.factories(<String, FakePlugin Function()>{
        alpha: () => FakePlugin(
          search: FakeSearchProvider(
            tracks: <SwayveTrack>[
              fakePluginTrack(pluginId: alpha, value: 'a', title: 'A Song'),
            ],
          ),
          stream: FakeStreamProvider(source: source),
        ),
      }),
    );
    catalog = PluginCatalog(
      plugins: manager,
      database: db,
      library: library,
      paths: paths,
      // Never the real one. These are about what a plugin publishes, and a
      // suite that sent a request per release to a donated public service
      // every time it ran would be slow, rude, and green or red depending on
      // the network.
      coverArt: PluginCoverArt.disabled(),
      httpClient: http,
    );
    await manager.restore();
    downloader = PluginDownloader(
      catalog: catalog,
      database: db,
      library: library,
      paths: paths,
      httpClient: http,
    );
    await catalog.search('song');
    return library.allTracks.firstWhere((Track t) => t.isPluginTrack);
  }

  /// A source that grants offline rights, pointing at [uri].
  SwayvePlayableSource keepable(String uri) => SwayvePlayableSource.directUrl(
    Uri.parse(uri),
    availability: const SwayveAvailability(streamable: true, downloadable: true),
    mimeType: 'audio/mp4',
  );

  setUp(() async {
    db = AppDatabase.openInMemory();
    tempRoot = Directory.systemTemp.createTempSync('swayve_plugin_download_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    library = LibraryStore(db)..reload();
    http = FakeHttpClient();
    FakePlugin.built.clear();
  });

  tearDown(() {
    downloader.dispose();
    catalog.dispose();
    manager.dispose();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  group('the permission is checked twice', () {
    test('a manifest that forbids copies stops it before any request',
        () async {
      final track = await start(
        manifestAllows: false,
        source: keepable('https://media.example/a.m4a'),
      );

      final kept = await downloader.download(<Track>[track]);

      expect(kept, 0);
      expect(http.requests, isEmpty);
      expect(downloader.lastError, contains('listening but not downloading'));
    });

    test('a source that forbids copies stops it even when the manifest allows',
        () async {
      final track = await start(
        manifestAllows: true,
        source: SwayvePlayableSource.directUrl(
          Uri.parse('https://media.example/a.m4a'),
          // The manifest said yes and this resolution says no. The SDK
          // requires the two to agree and the host to read both, so the
          // stricter answer wins — trusting the manifest alone is how a
          // service's terms get exceeded by a typo.
        ),
      );

      final kept = await downloader.download(<Track>[track]);

      expect(kept, 0);
      expect(http.requests, isEmpty);
      expect(downloader.lastError, contains('will not allow'));
    });

    test('a web embed cannot be kept, whatever anybody claims', () async {
      final track = await start(
        manifestAllows: true,
        source: SwayvePlayableSource.webEmbed(
          SwayveWebEmbed(
            kind: SwayveWebEmbedKind.inAppWebView,
            uri: Uri.parse('https://embed.example/a'),
          ),
          availability: const SwayveAvailability(
            streamable: true,
            downloadable: true,
          ),
        ),
      );

      final kept = await downloader.download(<Track>[track]);

      expect(kept, 0);
      expect(
        downloader.lastError,
        contains('embedded player'),
        reason: 'A page is not bytes to keep. A plugin whose declarations '
            'disagree with themselves must not produce half a file.',
      );
    });

    test('a plugin that is not running cannot be fetched from', () async {
      final track = await start(
        manifestAllows: true,
        source: keepable('https://media.example/a.m4a'),
      );
      await manager.setEnabled(alpha, false);

      expect(await downloader.download(<Track>[track]), 0);
      expect(downloader.lastError, contains('not running'));
    });
  });

  group('a download that is allowed', () {
    test('lands, and the row becomes a song on this device', () async {
      final track = await start(
        manifestAllows: true,
        source: keepable('https://media.example/a.m4a'),
      );
      http.body = List<int>.filled(4096, 7);

      final kept = await downloader.download(<Track>[track]);

      expect(kept, 1);
      final held = library.allTracks.firstWhere((Track t) => t.isPluginTrack);
      expect(held.syncState, SyncState.downloaded);
      expect(held.localPath, isNotNull);
      expect(File(held.localPath!).lengthSync(), 4096);
      expect(held.localSize, 4096);
      expect(
        held.isPlayableOffline,
        isTrue,
        reason: 'From this moment it is a file on this phone like any other: '
            'it plays with the network off and it counts against the storage '
            'budget.',
      );
    });

    test('the file is named for the container the plugin declared', () async {
      final track = await start(
        manifestAllows: true,
        source: SwayvePlayableSource.directUrl(
          Uri.parse('https://media.example/a'),
          availability: const SwayveAvailability(
            streamable: true,
            downloadable: true,
          ),
          mimeType: 'audio/webm; codecs="opus"',
        ),
      );
      http.body = List<int>.filled(256, 1);

      await downloader.download(<Track>[track]);

      final held = library.allTracks.firstWhere((Track t) => t.isPluginTrack);
      expect(held.localPath, endsWith('.webm'));
    });

    test('it is fetched in bounded pieces', () async {
      final track = await start(
        manifestAllows: true,
        source: keepable('https://media.example/a.m4a'),
      );
      http.body = List<int>.filled(256, 1);

      await downloader.download(<Track>[track]);

      expect(
        http.requests.single.headers['range'],
        'bytes=0-8388607',
        reason: 'Services routinely throttle one large response to a little '
            'above real-time while serving the same bytes at full speed in '
            'bounded ranges. Asking for the whole file at once turns a '
            'four-second download into a four-minute one.',
      );
    });

    test('only the plugin\'s own headers are sent', () async {
      final track = await start(
        manifestAllows: true,
        source: SwayvePlayableSource.directUrl(
          Uri.parse('https://media.example/a.m4a'),
          headers: const <String, String>{'x-from-plugin': 'yes'},
          availability: const SwayveAvailability(
            streamable: true,
            downloadable: true,
          ),
        ),
      );
      http.body = List<int>.filled(256, 1);

      await downloader.download(<Track>[track]);

      expect(http.requests.single.headers['x-from-plugin'], 'yes');
    });

    test('a refusal from the service marks the row rather than throwing',
        () async {
      final track = await start(
        manifestAllows: true,
        source: keepable('https://media.example/a.m4a'),
      );
      http.statusCode = 403;

      final kept = await downloader.download(<Track>[track]);

      expect(kept, 0);
      final row = library.allTracks.firstWhere((Track t) => t.isPluginTrack);
      expect(
        row.syncState,
        SyncState.failed,
        reason: 'Recoverable, so the row carries the durable half of the news '
            'and the list offers a retry.',
      );
      expect(downloader.lastError, contains('403'));
    });

    test('an empty body is a failure, not a zero-byte song', () async {
      final track = await start(
        manifestAllows: true,
        source: keepable('https://media.example/a.m4a'),
      );
      http.body = const <int>[];

      expect(await downloader.download(<Track>[track]), 0);
      final row = library.allTracks.firstWhere((Track t) => t.isPluginTrack);
      expect(row.syncState, SyncState.failed);
      expect(row.localPath, isNull);
    });
  });
}
