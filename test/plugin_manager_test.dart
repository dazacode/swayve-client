import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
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

    test('deleting deactivates, removes the record and wipes storage',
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
    });
  });

  test(
    'a bundle whose id has no compiled implementation is rejected without '
    'being persisted',
    () async {
      final bytes = buildTestPluginBundle(
        manifest: testManifest(id: 'dev.nobody.swayve.unknown'),
      );
      final path = '${tempRoot.path}/unknown.swayveplugin';
      await File(path).writeAsBytes(bytes);

      await manager.importFromFile(path);

      expect(manager.error, contains('does not include a compiled'));
      expect(manager.installed, isEmpty);
    },
  );

  test('a bundle that fails verification is rejected with the reader\'s '
      'own reason', () async {
    final path = '${tempRoot.path}/garbage.swayveplugin';
    await File(path).writeAsBytes('not a plugin'.codeUnits);

    await manager.importFromFile(path);

    expect(manager.error, isNotNull);
    expect(manager.installed, isEmpty);
  });

  test('inspect() reports a bundle\'s manifest without installing it',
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

    test('false for a capability the installed manifest does not declare',
        () {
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
        manager.declaresCapability('dev.nobody.swayve.ghost',
            SwayveCapability.webview),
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

      expect(
        manager.nameFor('dev.nobody.swayve.disabled'),
        'Disabled Source',
      );
    });

    test('falls back to the raw id for one nothing has installed', () {
      expect(manager.nameFor('dev.nobody.swayve.ghost'),
          'dev.nobody.swayve.ghost');
    });
  });
}
