import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/installed_plugin.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';

/// The device case, exactly: a Moving Visuals row stored from the real
/// pre-canvas bundle, opened by a build that carries the canvas code.
void main() {
  _importPrefersCompiledManifest();

  test(
    'the real pre-canvas manifest gains the Spotify cookie setting',
    () async {
      final db = AppDatabase.openInMemory();
      final tempRoot = Directory.systemTemp.createTempSync('swayve_real_');
      final paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
      addTearDown(() {
        db.dispose();
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });

      final old =
          jsonDecode(
                File(
                  'test/fixtures/visuals_manifest_pre_canvas.json',
                ).readAsStringSync(),
              )
              as Map<String, Object?>;

      db.upsertPlugin(
        InstalledPlugin(
          id: old['id']! as String,
          name: old['name']! as String,
          version: old['version']! as String,
          manifestJson: old,
          enabled: true,
          installedAt: DateTime(2026, 8, 30),
        ),
      );

      // Sanity: this is genuinely the stale state the screenshot shows.
      expect(db.plugins().single.secretSettings.map((s) => s['id']), <String>[
        'tidal_client_id',
        'tidal_client_secret',
      ]);

      final manager = PluginManager(database: db, paths: paths);
      addTearDown(manager.dispose);

      final refreshed = db.plugins().single;
      expect(
        refreshed.secretSettings.map((s) => s['id']),
        contains('spotify_sp_dc'),
        reason: 'the compiled manifest declares it; the refresh must apply it',
      );
      // By id rather than by count: the manifest grows settings over time, and
      // a count would fail every time it does while proving nothing.
      expect(
        manager.installed.single.secretSettings.map((s) => s['id']),
        containsAll(<String>[
          'spotify_sp_dc',
          'spotify_client_id',
          'spotify_client_secret',
        ]),
      );
    },
  );
}

/// Importing a stale bundle must not write a stale manifest.
///
/// The startup refresh alone was not enough. A published `.swayveplugin` can
/// be months behind the plugin compiled into the binary, so importing one
/// *after* launch wrote the old manifest over a database the refresh had
/// already been through — and the newly-declared setting stayed invisible
/// until the next relaunch. That is the shape of the missing Spotify cookie
/// field.
void _importPrefersCompiledManifest() {
  group('importing a bundle older than the code', () {
    const ytmBundlePath =
        'swayve-plugins/dist/youtube_music-0.1.0.swayveplugin';
    const ytmId = 'app.swayve.plugins.youtube_music';

    late AppDatabase db;
    late Directory tempRoot;
    late AppPaths paths;

    setUp(() async {
      db = AppDatabase.openInMemory();
      tempRoot = Directory.systemTemp.createTempSync('swayve_import_');
      paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    });

    tearDown(() {
      db.dispose();
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    test('the compiled manifest wins over the bundle it came in', () async {
      if (!File(ytmBundlePath).existsSync()) {
        markTestSkipped('$ytmBundlePath not built.');
        return;
      }

      const fresh = <String, Object?>{
        'id': ytmId,
        'name': 'YouTube Music',
        'version': '9.9.9',
        'settings': <Object?>[
          <String, Object?>{'id': 'a_setting_added_later', 'type': 'secret'},
        ],
      };

      final manager = PluginManager(
        database: db,
        paths: paths,
        manifests: <String, Map<String, Object?> Function()>{
          ytmId: () => fresh,
        },
      );
      addTearDown(manager.dispose);

      await manager.importFromFile(ytmBundlePath);

      expect(manager.error, isNull);
      final record = manager.installed.single;
      expect(record.manifestJson, fresh);
      expect(record.version, '9.9.9');
      expect(
        record.secretSettings.map((s) => s['id']),
        contains('a_setting_added_later'),
        reason: 'the field must appear without relaunching',
      );
    });

    test('a bundle with no compiled manifest keeps its own', () async {
      if (!File(ytmBundlePath).existsSync()) {
        markTestSkipped('$ytmBundlePath not built.');
        return;
      }

      final manager = PluginManager(
        database: db,
        paths: paths,
        manifests: const <String, Map<String, Object?> Function()>{},
      );
      addTearDown(manager.dispose);

      await manager.importFromFile(ytmBundlePath);

      expect(manager.error, isNull);
      // The bundle's own manifest, untouched.
      expect(manager.installed.single.id, ytmId);
      expect(manager.installed.single.manifestJson['entrypoint'], isNotNull);
    });
  });
}
