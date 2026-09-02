import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/plugins/plugin_repository.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_plugin.dart';
import 'support/plugin_bundle_builder.dart';

/// `PluginManager`'s lifecycle, exercised against a real bundle for the
/// activation path — proving `swayve_plugin_registry` is actually wired up
/// end to end, not just present in `pubspec.yaml` — and hand-built bundles
/// for the paths a real bundle can't easily produce.
void main() {
  late AppDatabase db;
  late Directory tempRoot;
  late AppPaths paths;
  late PluginManager manager;

  final ytmBundlePath = 'swayve-plugins/dist/youtube_music-0.1.0.swayveplugin';

  setUp(() async {
    db = AppDatabase.openInMemory();
    tempRoot = Directory.systemTemp.createTempSync('swayve_plugin_manager_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    manager = PluginManager(database: db, paths: paths);
  });

  tearDown(() {
    manager.dispose();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  group('importing a real, registry-known bundle', () {
    test('activates it and persists it as enabled', () async {
      if (!File(ytmBundlePath).existsSync()) {
        markTestSkipped('$ytmBundlePath not built.');
        return;
      }

      await manager.importFromFile(ytmBundlePath);

      expect(manager.error, isNull);
      expect(manager.installed, hasLength(1));
      final record = manager.installed.single;
      expect(record.id, 'app.swayve.plugins.youtube_music');
      expect(record.enabled, isTrue);
      expect(manager.isActive(record.id), isTrue);
    });

    test('disabling deactivates without deleting the record', () async {
      if (!File(ytmBundlePath).existsSync()) {
        markTestSkipped('$ytmBundlePath not built.');
        return;
      }
      await manager.importFromFile(ytmBundlePath);
      final id = manager.installed.single.id;

      await manager.setEnabled(id, false);

      expect(manager.error, isNull);
      expect(manager.isActive(id), isFalse);
      expect(manager.installed.single.enabled, isFalse);
    });

    test('re-enabling reactivates it', () async {
      if (!File(ytmBundlePath).existsSync()) {
        markTestSkipped('$ytmBundlePath not built.');
        return;
      }
      await manager.importFromFile(ytmBundlePath);
      final id = manager.installed.single.id;
      await manager.setEnabled(id, false);

      await manager.setEnabled(id, true);

      expect(manager.error, isNull);
      expect(manager.isActive(id), isTrue);
    });

    test(
      'deleting deactivates, removes the record and wipes storage',
      () async {
        if (!File(ytmBundlePath).existsSync()) {
          markTestSkipped('$ytmBundlePath not built.');
          return;
        }
        await manager.importFromFile(ytmBundlePath);
        final id = manager.installed.single.id;
        final storageDir = paths.pluginDir(id);
        expect(storageDir.existsSync(), isTrue);

        await manager.delete(id);

        expect(manager.installed, isEmpty);
        expect(manager.isActive(id), isFalse);
        expect(storageDir.existsSync(), isFalse);
      },
    );
  });

  test('a bundle whose id has no compiled implementation is rejected without '
      'being persisted', () async {
    final bytes = buildTestPluginBundle(
      manifest: testManifest(id: 'dev.nobody.swayve.unknown'),
    );
    final path = '${tempRoot.path}/unknown.swayveplugin';
    await File(path).writeAsBytes(bytes);

    await manager.importFromFile(path);

    expect(manager.error, contains('does not include a compiled'));
    expect(manager.installed, isEmpty);
  });

  test('a bundle that fails verification is rejected with the reader\'s '
      'own reason', () async {
    final path = '${tempRoot.path}/garbage.swayveplugin';
    await File(path).writeAsBytes('not a plugin'.codeUnits);

    await manager.importFromFile(path);

    expect(manager.error, isNotNull);
    expect(manager.installed, isEmpty);
  });

  test(
    'inspect() reports a bundle\'s manifest without installing it',
    () async {
      final bytes = buildTestPluginBundle(
        manifest: testManifest(
          id: 'dev.nobody.swayve.unknown',
          permissions: ['network'],
        ),
      );
      final path = '${tempRoot.path}/inspect-only.swayveplugin';
      await File(path).writeAsBytes(bytes);

      final manifest = await manager.inspect(path);

      expect(manifest.id, 'dev.nobody.swayve.unknown');
      expect(manifest.permissions, ['network']);
      expect(manager.installed, isEmpty);
    },
  );

  group('adding from a repository', () {
    /// A repository holding one plugin's `plugin.json`, answered without a
    /// network.
    PluginRepositorySource sourceHolding(Map<String, Object?> manifest) {
      return PluginRepositorySource(
        httpClient: MockClient((request) async {
          if (request.url.path.contains('/git/trees/')) {
            return http.Response(
              jsonEncode({
                'tree': [
                  {'path': 'the_plugin/plugin.json', 'type': 'blob'},
                ],
              }),
              200,
            );
          }
          if (request.url.host == 'raw.githubusercontent.com') {
            return http.Response(jsonEncode(manifest), 200);
          }
          return http.Response('not found', 404);
        }),
      );
    }

    test('a manifest found in one installs exactly as a bundle does', () async {
      manager.dispose();
      manager = PluginManager(
        database: db,
        paths: paths,
        factories: FakePlugin.factories({
          'dev.nobody.swayve.repo': FakePlugin.new,
        }),
        repository: sourceHolding(
          testManifest(
            id: 'dev.nobody.swayve.repo',
            name: 'Repo Plugin',
            permissions: ['network'],
          ),
        ),
      );

      final found = await manager.discoverInRepository('github.com/o/r');
      expect(found, hasLength(1));
      expect(found.single.manifest.name, 'Repo Plugin');
      expect(manager.installed, isEmpty, reason: 'finding is not installing');

      await manager.importManifest(found.single.manifest);

      expect(manager.error, isNull);
      expect(manager.installed.single.id, 'dev.nobody.swayve.repo');
      expect(manager.isActive('dev.nobody.swayve.repo'), isTrue);
    });

    test('a repository whose plugin this build has no code for is refused, not '
        'half-installed', () async {
      manager.dispose();
      manager = PluginManager(
        database: db,
        paths: paths,
        repository: sourceHolding(
          testManifest(id: 'dev.nobody.swayve.uncompiled'),
        ),
      );

      final found = await manager.discoverInRepository('o/r');
      await manager.importManifest(found.single.manifest);

      expect(manager.error, contains('does not include a compiled'));
      expect(manager.installed, isEmpty);
    });

    test('a repository with no plugin in it reports why', () async {
      manager.dispose();
      manager = PluginManager(
        database: db,
        paths: paths,
        repository: PluginRepositorySource(
          httpClient: MockClient(
            (request) async =>
                http.Response(jsonEncode({'tree': <Object?>[]}), 200),
          ),
        ),
      );

      expect(await manager.discoverInRepository('o/r'), isEmpty);
      expect(manager.error, contains('No Swayve plugin in o/r'));
    });
  });

  group('checking a repository for a newer version', () {
    /// A repository serving exactly [manifest], with no network involved.
    ///
    /// Deliberately the same shape as `sourceHolding` above rather than shared
    /// with it: that one is fixed to `the_plugin/`, and these tests need the
    /// path to vary so a repository can be made to hold a *different* plugin
    /// than the one being asked about.
    PluginRepositorySource repositoryServing(
      Map<String, Object?> manifest, {
      String directory = 'the_plugin',
    }) {
      return PluginRepositorySource(
        httpClient: MockClient((request) async {
          if (request.url.path.contains('/git/trees/')) {
            return http.Response(
              jsonEncode({
                'tree': [
                  {'path': '$directory/plugin.json', 'type': 'blob'},
                ],
              }),
              200,
            );
          }
          if (request.url.host == 'raw.githubusercontent.com') {
            return http.Response(jsonEncode(manifest), 200);
          }
          return http.Response('not found', 404);
        }),
      );
    }

    const id = 'dev.nobody.swayve.repo';

    /// A manager with [id] already installed at [installedVersion], whose
    /// repository publishes [publishedVersion].
    Future<PluginManager> installedAt(
      String installedVersion, {
      required String publishedVersion,
    }) async {
      manager.dispose();
      manager = PluginManager(
        database: db,
        paths: paths,
        factories: FakePlugin.factories({id: FakePlugin.new}),
        repository: repositoryServing(
          testManifest(id: id, name: 'Repo Plugin', version: installedVersion),
        ),
      );
      final found = await manager.discoverInRepository('github.com/o/r');
      await manager.importManifest(found.single.manifest);
      expect(manager.installed.single.version, installedVersion);

      // Swap in a repository that has moved on, leaving the install alone.
      manager.dispose();
      manager = PluginManager(
        database: db,
        paths: paths,
        factories: FakePlugin.factories({id: FakePlugin.new}),
        repository: repositoryServing(
          testManifest(id: id, name: 'Repo Plugin', version: publishedVersion),
        ),
      );
      return manager;
    }

    test('a newer published version is offered', () async {
      final manager = await installedAt('0.1.0', publishedVersion: '0.2.0');

      final result = await manager.checkRepositoryForUpdate(
        pluginId: id,
        input: 'github.com/o/r',
      );

      expect(result.outcome, PluginUpdateOutcome.updateAvailable);
      expect(result.plugin?.manifest.version, '0.2.0');
      expect(result.installedVersion, '0.1.0');
    });

    test('the same version is up to date, not an update', () async {
      final manager = await installedAt('0.2.0', publishedVersion: '0.2.0');

      final result = await manager.checkRepositoryForUpdate(
        pluginId: id,
        input: 'github.com/o/r',
      );

      expect(result.outcome, PluginUpdateOutcome.upToDate);
      expect(result.plugin?.manifest.version, '0.2.0');
    });

    test('an older published version is up to date too', () async {
      final manager = await installedAt('0.3.0', publishedVersion: '0.2.0');

      final result = await manager.checkRepositoryForUpdate(
        pluginId: id,
        input: 'github.com/o/r',
      );

      expect(
        result.outcome,
        PluginUpdateOutcome.upToDate,
        reason: 'a repository that has fallen behind is not an update',
      );
    });

    test('the address is remembered, so the next check need not ask', () async {
      final manager = await installedAt('0.1.0', publishedVersion: '0.2.0');
      expect(manager.updateSourceFor(id), isNull);

      await manager.checkRepositoryForUpdate(
        pluginId: id,
        input: 'github.com/o/r',
      );

      expect(manager.updateSourceFor(id), 'github.com/o/r');
    });

    test('a repository holding some other plugin says so, rather than '
        'reporting no update', () async {
      await installedAt('0.1.0', publishedVersion: '0.2.0');
      manager.dispose();
      manager = PluginManager(
        database: db,
        paths: paths,
        factories: FakePlugin.factories({id: FakePlugin.new}),
        repository: repositoryServing(
          testManifest(id: 'dev.nobody.swayve.somethingelse', version: '9.0.0'),
          directory: 'other',
        ),
      );

      final result = await manager.checkRepositoryForUpdate(
        pluginId: id,
        input: 'github.com/o/other',
      );

      expect(result.outcome, PluginUpdateOutcome.notInRepository);
      expect(result.plugin, isNull);
    });

    test(
      'a repository that cannot be read is unreadable, not up to date',
      () async {
        manager.dispose();
        manager = PluginManager(
          database: db,
          paths: paths,
          repository: PluginRepositorySource(
            httpClient: MockClient(
              (request) async => http.Response('nope', 500),
            ),
          ),
        );

        final result = await manager.checkRepositoryForUpdate(
          pluginId: id,
          input: 'github.com/o/r',
        );

        expect(
          result.outcome,
          PluginUpdateOutcome.unreadable,
          reason:
              'telling somebody they are current when nothing was reached is '
              'the one wrong answer here',
        );
      },
    );

    test(
      'isCompiledInto answers for what this build can actually run',
      () async {
        manager.dispose();
        manager = PluginManager(
          database: db,
          paths: paths,
          factories: FakePlugin.factories({id: FakePlugin.new}),
        );

        expect(manager.isCompiledInto(id), isTrue);
        expect(manager.isCompiledInto('dev.nobody.swayve.absent'), isFalse);
      },
    );
  });

  group('declaresCapability()', () {
    test('true for a capability the installed manifest declares', () {
      installFakePlugin(
        db,
        id: 'dev.nobody.swayve.watchable',
        name: 'Watchable',
        capabilities: ['search', 'streaming', 'webview'],
      );
      manager = PluginManager(database: db, paths: paths);

      expect(
        manager.declaresCapability(
          'dev.nobody.swayve.watchable',
          SwayveCapability.webview,
        ),
        isTrue,
      );
    });

    test('false for a capability the installed manifest does not declare', () {
      // The SoundCloud case this exists for: audio-only, so no `webview`.
      installFakePlugin(
        db,
        id: 'dev.nobody.swayve.audio-only',
        name: 'Audio Only',
        capabilities: ['search', 'streaming'],
      );
      manager = PluginManager(database: db, paths: paths);

      expect(
        manager.declaresCapability(
          'dev.nobody.swayve.audio-only',
          SwayveCapability.webview,
        ),
        isFalse,
      );
    });

    test('false for an id nothing has installed', () {
      expect(
        manager.declaresCapability(
          'dev.nobody.swayve.ghost',
          SwayveCapability.webview,
        ),
        isFalse,
      );
    });
  });

  group('nameFor()', () {
    test('the installed name for a plugin that is enabled', () {
      installFakePlugin(
        db,
        id: 'dev.nobody.swayve.watchable',
        name: 'Watchable',
      );
      manager = PluginManager(database: db, paths: paths);

      expect(manager.nameFor('dev.nobody.swayve.watchable'), 'Watchable');
    });

    test('still resolves the name for a plugin that is disabled', () {
      // The source label on an artist/album page has to name a plugin even
      // when it is switched off — its tracks can still be sitting in that
      // artist's or album's track list.
      installFakePlugin(
        db,
        id: 'dev.nobody.swayve.disabled',
        name: 'Disabled Source',
        enabled: false,
      );
      manager = PluginManager(database: db, paths: paths);

      expect(manager.nameFor('dev.nobody.swayve.disabled'), 'Disabled Source');
    });

    test('falls back to the raw id for one nothing has installed', () {
      expect(
        manager.nameFor('dev.nobody.swayve.ghost'),
        'dev.nobody.swayve.ghost',
      );
    });
  });
}
