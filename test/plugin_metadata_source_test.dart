import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/metadata/resolver/metadata_query.dart';
import 'package:music_sync/core/metadata/resolver/sources/plugin_metadata_source.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:path/path.dart' as p;

import 'support/fake_plugin.dart';

/// Running plugins as metadata sources: fanning a query out to every plugin
/// that registered `metadataSearch`, and routing a pasted URL to whichever
/// plugin declared it.
void main() {
  late Directory sandbox;
  late AppPaths paths;
  late AppDatabase db;
  late PluginManager plugins;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_pluginmeta_');
    paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'pc')));
    db = AppDatabase.openInMemory();
    FakePlugin.built.clear();
  });

  tearDown(() {
    plugins.dispose();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold a handle briefly; the temp dir is disposable.
    }
  });

  group('pluginMetadataSources', () {
    test(
      'one source per running plugin with a metadataSearch provider',
      () async {
        installFakePlugin(
          db,
          id: 'plugin.a',
          name: 'Plugin A',
          capabilities: ['metadata_search'],
        );
        installFakePlugin(
          db,
          id: 'plugin.b',
          name: 'Plugin B',
          capabilities: ['search'],
        );
        plugins = PluginManager(
          database: db,
          paths: paths,
          factories: FakePlugin.factories({
            'plugin.a': () =>
                FakePlugin(metadataSearch: FakeMetadataSearchProvider()),
            'plugin.b': FakePlugin.new,
          }),
        );
        await plugins.restore();

        final sources = pluginMetadataSources(plugins);

        expect(sources, hasLength(1));
        expect(sources.single.sourceId, 'plugin.a');
        expect(sources.single.displayName, 'Plugin A');
      },
    );

    test('a disabled plugin contributes nothing', () async {
      installFakePlugin(
        db,
        id: 'plugin.a',
        name: 'Plugin A',
        capabilities: ['metadata_search'],
        enabled: false,
      );
      plugins = PluginManager(
        database: db,
        paths: paths,
        factories: FakePlugin.factories({
          'plugin.a': () =>
              FakePlugin(metadataSearch: FakeMetadataSearchProvider()),
        }),
      );
      await plugins.restore();

      expect(pluginMetadataSources(plugins), isEmpty);
    });

    test(
      'search fans the query out to the plugin and maps its answer',
      () async {
        final provider = FakeMetadataSearchProvider(
          candidates: [
            fakePluginMetadataCandidate(
              providerItemId: 'yt123',
              title: 'Bloom (Extended Intro Mix)',
              artists: const ['Sultan + Shepard'],
              duration: const Duration(minutes: 7, seconds: 3),
            ),
          ],
        );
        installFakePlugin(
          db,
          id: 'youtube_music',
          name: 'YouTube Music',
          capabilities: ['metadata_search'],
        );
        plugins = PluginManager(
          database: db,
          paths: paths,
          factories: FakePlugin.factories({
            'youtube_music': () => FakePlugin(metadataSearch: provider),
          }),
        );
        await plugins.restore();

        final results = await pluginMetadataSources(plugins).single.search(
          const MetadataQuery(
            title: 'Bloom (Extended Intro Mix)',
            artists: ['Sultan + Shepard'],
          ),
        );

        expect(provider.queries, hasLength(1));
        expect(provider.queries.single.title, 'Bloom (Extended Intro Mix)');
        expect(results, hasLength(1));
        expect(results.single.sourceId, 'youtube_music');
        expect(results.single.providerItemId, 'yt123');
        expect(results.single.duration, const Duration(minutes: 7, seconds: 3));
      },
    );
  });

  group('resolveMetadataUrl', () {
    test('routes to the running plugin that declared the host', () async {
      final candidate = fakePluginMetadataCandidate(
        providerItemId: 'abc123',
        title: 'Resolved Track',
      );
      final provider = FakeMetadataSearchProvider(urlCandidate: candidate);
      installFakePlugin(
        db,
        id: 'youtube_music',
        name: 'YouTube Music',
        capabilities: ['metadata_search'],
        supportedHosts: {'music.youtube.com', 'youtu.be'},
      );
      plugins = PluginManager(
        database: db,
        paths: paths,
        factories: FakePlugin.factories({
          'youtube_music': () => FakePlugin(metadataSearch: provider),
        }),
      );
      await plugins.restore();

      final resolution = await resolveMetadataUrl(
        Uri.parse('https://music.youtube.com/watch?v=abc123'),
        plugins,
      );

      expect(resolution, isA<MetadataUrlFound>());
      final found = resolution as MetadataUrlFound;
      expect(found.pluginId, 'youtube_music');
      expect(found.candidate.title, 'Resolved Track');
      expect(provider.urls.single.host, 'music.youtube.com');
    });

    test('a host no plugin declares resolves to not recognized', () async {
      installFakePlugin(
        db,
        id: 'youtube_music',
        name: 'YouTube Music',
        capabilities: ['metadata_search'],
        supportedHosts: {'music.youtube.com'},
      );
      plugins = PluginManager(
        database: db,
        paths: paths,
        factories: FakePlugin.factories({
          'youtube_music': () =>
              FakePlugin(metadataSearch: FakeMetadataSearchProvider()),
        }),
      );
      await plugins.restore();

      final resolution = await resolveMetadataUrl(
        Uri.parse('https://soundcloud.com/someone/a-track'),
        plugins,
      );

      expect(resolution, isA<MetadataUrlNotRecognized>());
    });

    test(
      'a host declared by a disabled plugin asks the user to switch it on',
      () async {
        installFakePlugin(
          db,
          id: 'youtube_music',
          name: 'YouTube Music',
          capabilities: ['metadata_search'],
          supportedHosts: {'music.youtube.com'},
          enabled: false,
        );
        plugins = PluginManager(
          database: db,
          paths: paths,
          factories: FakePlugin.factories({
            'youtube_music': () =>
                FakePlugin(metadataSearch: FakeMetadataSearchProvider()),
          }),
        );
        await plugins.restore();

        final resolution = await resolveMetadataUrl(
          Uri.parse('https://music.youtube.com/watch?v=abc123'),
          plugins,
        );

        expect(resolution, isA<MetadataUrlNeedsPlugin>());
        final needsPlugin = resolution as MetadataUrlNeedsPlugin;
        expect(needsPlugin.pluginId, 'youtube_music');
        expect(needsPlugin.pluginName, 'YouTube Music');
      },
    );

    test(
      'the plugin recognises the host but has nothing for this URL',
      () async {
        installFakePlugin(
          db,
          id: 'youtube_music',
          name: 'YouTube Music',
          capabilities: ['metadata_search'],
          supportedHosts: {'music.youtube.com'},
        );
        plugins = PluginManager(
          database: db,
          paths: paths,
          factories: FakePlugin.factories({
            'youtube_music': () =>
                FakePlugin(metadataSearch: FakeMetadataSearchProvider()),
          }),
        );
        await plugins.restore();

        final resolution = await resolveMetadataUrl(
          Uri.parse('https://music.youtube.com/watch?v=nope'),
          plugins,
        );

        expect(resolution, isA<MetadataUrlEmpty>());
      },
    );
  });
}
