import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/installed_plugin.dart';
import 'package:music_sync/core/plugins/compiled_plugins.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';

/// Keeping a stored manifest in step with the code that ships beside it.
///
/// The bug this prevents has no error in it, which is why it needs a test
/// rather than a log line: a plugin gains a setting, the app updates, the
/// settings screen renders fields from the manifest it stored a year ago,
/// the new setting has no field, its value reads empty forever, and the
/// feature it gates does nothing. `visuals` gaining `spotify_sp_dc` is
/// exactly that shape.
void main() {
  late AppDatabase db;
  late Directory tempRoot;
  late AppPaths paths;
  final managers = <PluginManager>[];

  setUp(() async {
    db = AppDatabase.openInMemory();
    tempRoot = Directory.systemTemp.createTempSync('swayve_manifest_refresh_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
  });

  tearDown(() {
    for (final manager in managers) {
      manager.dispose();
    }
    managers.clear();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  /// A manager over [manifests], disposed for us afterwards.
  PluginManager managerWith(
    Map<String, Map<String, Object?> Function()> manifests,
  ) {
    final manager = PluginManager(
      database: db,
      paths: paths,
      factories: const {},
      manifests: manifests,
    );
    managers.add(manager);
    return manager;
  }

  void store(
    InstalledPlugin plugin,
  ) => db.upsertPlugin(plugin);

  InstalledPlugin stored(String id) =>
      db.plugins().firstWhere((p) => p.id == id);

  InstalledPlugin row({
    String id = 'app.swayve.test',
    String name = 'Test',
    String version = '1.0.0',
    Map<String, Object?> manifest = const <String, Object?>{},
    bool enabled = true,
  }) => InstalledPlugin(
    id: id,
    name: name,
    version: version,
    manifestJson: manifest,
    enabled: enabled,
    installedAt: DateTime(2025),
  );

  group('refreshing a stored manifest', () {
    test('a setting added since install becomes visible', () {
      // The whole point. Before: a manifest with one setting. After: the
      // manifest the code was built from, which has two.
      store(
        row(
          manifest: const <String, Object?>{
            'id': 'app.swayve.test',
            'name': 'Test',
            'version': '1.0.0',
            'settings': <Object?>[
              <String, Object?>{'id': 'old_setting', 'type': 'secret'},
            ],
          },
        ),
      );

      managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{
          'id': 'app.swayve.test',
          'name': 'Test',
          'version': '1.0.0',
          'settings': <Object?>[
            <String, Object?>{'id': 'old_setting', 'type': 'secret'},
            <String, Object?>{'id': 'spotify_sp_dc', 'type': 'secret'},
          ],
        },
      });

      expect(
        stored('app.swayve.test').secretSettings.map((s) => s['id']),
        containsAll(<String>['old_setting', 'spotify_sp_dc']),
      );
    });

    test('a renamed or re-versioned plugin follows its manifest', () {
      store(row(name: 'Old Name', version: '0.1.0'));
      managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{
          'id': 'app.swayve.test',
          'name': 'New Name',
          'version': '0.2.0',
        },
      });

      final refreshed = stored('app.swayve.test');
      expect(refreshed.name, 'New Name');
      expect(refreshed.version, '0.2.0');
    });

    test('the manager exposes the refreshed row, not the stale one', () {
      // It refreshes in the constructor precisely so nothing can read the old
      // value first: a screen built from a stale row is built once.
      store(row(manifest: const <String, Object?>{'capabilities': <Object?>[]}));
      final manager = managerWith(
        <String, Map<String, Object?> Function()>{
          'app.swayve.test': () => const <String, Object?>{
            'id': 'app.swayve.test',
            'capabilities': <Object?>['visuals'],
          },
        },
      );
      expect(manager.installed.single.capabilities, <String>['visuals']);
    });
  });

  group('what a refresh must not do', () {
    test('a disabled plugin stays disabled', () {
      // A refresh is not an install. Switching something back on that
      // somebody switched off would be the worst possible side effect.
      store(row(enabled: false, manifest: const <String, Object?>{'a': 1}));
      managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{'a': 2},
      });
      expect(stored('app.swayve.test').enabled, isFalse);
    });

    test('the original install date survives', () {
      store(row(manifest: const <String, Object?>{'a': 1}));
      managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{'a': 2},
      });
      expect(stored('app.swayve.test').installedAt, DateTime(2025));
    });

    test('a plugin with no compiled manifest is left alone', () {
      // Absence means "nothing fresher to offer" — a community plugin keeps
      // the manifest it shipped with.
      const original = <String, Object?>{'id': 'community', 'settings': null};
      store(row(id: 'community', manifest: original));
      managerWith(const <String, Map<String, Object?> Function()>{});
      expect(stored('community').manifestJson, original);
    });

    test('an empty compiled manifest never wipes a stored one', () {
      // The failure mode that would make absence and emptiness the same
      // thing, and destroy a good row.
      const original = <String, Object?>{'id': 'app.swayve.test', 'a': 1};
      store(row(manifest: original));
      managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{},
      });
      expect(stored('app.swayve.test').manifestJson, original);
    });

    test('an unchanged manifest is not rewritten', () {
      // Deep equality rather than comparing encoded JSON: two encodings of
      // one document can differ on key order alone, which would rewrite every
      // manifest on every startup.
      const manifest = <String, Object?>{
        'id': 'app.swayve.test',
        'settings': <Object?>[
          <String, Object?>{'id': 'a', 'type': 'secret'},
        ],
      };
      store(row(manifest: manifest, enabled: false));
      managerWith(<String, Map<String, Object?> Function()>{
        // A structurally identical map built in a different order.
        'app.swayve.test': () => <String, Object?>{
          'settings': <Object?>[
            <String, Object?>{'type': 'secret', 'id': 'a'},
          ],
          'id': 'app.swayve.test',
        },
      });
      expect(stored('app.swayve.test').manifestJson, manifest);
      expect(stored('app.swayve.test').enabled, isFalse);
    });

    test('a newly declared permission is not granted by the refresh', () {
      // The stored manifest is the grant: `InstalledPlugin.permissions` reads
      // it and `_permissionsOf` hands exactly that to the host context. So a
      // refresh that wrote the fresh manifest verbatim would widen what the
      // plugin may reach because the app restarted, which is the one thing a
      // permission model may never do.
      store(
        row(
          manifest: const <String, Object?>{
            'id': 'app.swayve.test',
            'name': 'Test',
            'version': '1.0.0',
            'permissions': <Object?>['network'],
          },
        ),
      );

      managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{
          'id': 'app.swayve.test',
          'name': 'Test',
          'version': '1.1.0',
          'permissions': <Object?>['network', 'storage'],
          'settings': <Object?>[
            <String, Object?>{'id': 'new_setting', 'type': 'secret'},
          ],
        },
      });

      final refreshed = stored('app.swayve.test');
      expect(
        refreshed.permissions,
        const <String>['network'],
        reason: 'storage was never agreed to and must not appear in the grant',
      );
      // The rest of the fresh manifest still lands — withholding a permission
      // must not cost the plugin the setting the refresh exists to deliver.
      expect(
        refreshed.secretSettings.map((s) => s['id']),
        contains('new_setting'),
      );
      expect(refreshed.version, '1.1.0');
    });

    test('the withheld permission is offered for consent, not discarded', () {
      store(
        row(
          manifest: const <String, Object?>{
            'id': 'app.swayve.test',
            'permissions': <Object?>['network'],
          },
        ),
      );

      final manager = managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{
          'id': 'app.swayve.test',
          'permissions': <Object?>['network', 'storage'],
        },
      });

      expect(manager.pendingPermissionsFor('app.swayve.test'), <String>[
        'storage',
      ]);
      expect(manager.hasPendingPermissions, isTrue);
    });

    test('saying yes is what grants it, and it sticks', () async {
      store(
        row(
          manifest: const <String, Object?>{
            'id': 'app.swayve.test',
            'permissions': <Object?>['network'],
          },
        ),
      );

      final manager = managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{
          'id': 'app.swayve.test',
          'permissions': <Object?>['network', 'storage'],
        },
      });

      await manager.grantPendingPermissions('app.swayve.test');

      expect(
        stored('app.swayve.test').permissions,
        containsAll(<String>['network', 'storage']),
      );
      expect(manager.pendingPermissionsFor('app.swayve.test'), isEmpty);
      expect(manager.hasPendingPermissions, isFalse);
    });

    test('a permission the new manifest drops is not kept alive', () {
      // The grant is an intersection, so this direction narrows: a plugin that
      // stopped asking for something does not keep it because it once had it.
      store(
        row(
          manifest: const <String, Object?>{
            'id': 'app.swayve.test',
            'permissions': <Object?>['network', 'storage'],
          },
        ),
      );

      final manager = managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{
          'id': 'app.swayve.test',
          'permissions': <Object?>['network'],
        },
      });

      expect(stored('app.swayve.test').permissions, const <String>['network']);
      expect(manager.pendingPermissionsFor('app.swayve.test'), isEmpty);
    });

    test('nothing installed means nothing written', () {
      managerWith(<String, Map<String, Object?> Function()>{
        'app.swayve.test': () => const <String, Object?>{'a': 1},
      });
      expect(db.plugins(), isEmpty);
    });
  });

  group('the real compiled catalogue', () {
    test('visuals ships a manifest declaring the Spotify cookie setting', () {
      // The end-to-end fact this whole mechanism was built for: an installed
      // copy of Moving Visuals predating the canvas source picks up the
      // sp_dc field on the next launch, with no re-import.
      final bundled = kCompiledPluginManifests['app.swayve.plugins.visuals'];
      expect(
        bundled,
        isNotNull,
        reason: 'visuals must carry a compiled manifest for the refresh',
      );

      store(
        row(
          id: 'app.swayve.plugins.visuals',
          name: 'Moving Visuals',
          version: '0.1.0',
          manifest: const <String, Object?>{
            'id': 'app.swayve.plugins.visuals',
            'settings': <Object?>[
              <String, Object?>{'id': 'tidal_client_id', 'type': 'secret'},
            ],
          },
        ),
      );
      managerWith(kCompiledPluginManifests);

      expect(
        stored('app.swayve.plugins.visuals').secretSettings.map((s) => s['id']),
        contains('spotify_sp_dc'),
      );
    });
  });
}
