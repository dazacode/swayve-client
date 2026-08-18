import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/installed_plugin.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/plugin_bundle_builder.dart';

/// What `PluginManager` answers about a plugin *as a source*.
///
/// Everything here is read off the stored manifest rather than off a running
/// instance, and that is the property under test as much as the values are: a
/// search screen has to draw the row for a source that is switched off, and it
/// cannot ask a plugin that is not there.
void main() {
  late AppDatabase db;
  late Directory tempRoot;
  late AppPaths paths;
  PluginManager? manager;

  setUp(() async {
    db = AppDatabase.openInMemory();
    tempRoot = Directory.systemTemp.createTempSync('swayve_plugin_sources_');
    paths = await AppPaths.forRoot(tempRoot, makeCurrent: false);
    manager = null;
  });

  tearDown(() {
    manager?.dispose();
    db.dispose();
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  /// A manager reading whatever is in the database.
  ///
  /// Built on first use rather than in `setUp`, because `PluginManager` reads
  /// the installed list once at construction — so every test installs first
  /// and reads after, which is also the real order: a cold launch finds rows
  /// already written.
  PluginManager read() =>
      manager ??= PluginManager(database: db, paths: paths);

  /// Writes a plugin record straight into the database, bypassing activation,
  /// because none of this depends on the plugin running — which is the point.
  void install(
    String id, {
    Map<String, Object?>? source,
    List<String> capabilities = const ['search', 'catalog'],
    bool enabled = true,
  }) {
    final json = testManifest(id: id, capabilities: capabilities);
    if (source != null) json['source'] = source;
    db.upsertPlugin(
      InstalledPlugin(
        id: id,
        name: 'Fixture Plugin',
        version: '0.1.0',
        manifestJson: json,
        enabled: enabled,
        installedAt: DateTime.utc(2026),
      ),
    );
  }

  group('sourceFor', () {
    test('answers what the manifest declared', () {
      install(
        'dev.test.swayve.one',
        source: const {
          'sourceId': 'fixture_service',
          'displayName': 'Fixture Service',
          'iconName': 'fixture_service',
          'contentTypes': ['songs', 'artists'],
        },
      );

      final source = read().sourceFor('dev.test.swayve.one');

      expect(source, isNotNull);
      expect(source!.sourceId, 'fixture_service');
      expect(source.displayName, 'Fixture Service');
      expect(source.iconName, 'fixture_service');
      expect(source.contentTypes, {
        SwayveContentType.songs,
        SwayveContentType.artists,
      });
      expect(source.canSearch, isTrue);
    });

    test('answers for a plugin that is switched off', () {
      // A source somebody switched off is still a source. Hiding it is how an
      // interface loses the only affordance that would switch it back on.
      install(
        'dev.test.swayve.one',
        enabled: false,
        source: const {'sourceId': 'fixture_service'},
      );

      expect(read().isActive('dev.test.swayve.one'), isFalse);
      expect(read().sourceFor('dev.test.swayve.one'), isNotNull);
    });

    test('answers null for a plugin that declared none', () {
      install('dev.test.swayve.one');
      expect(read().sourceFor('dev.test.swayve.one'), isNull);
    });

    test('answers null for an id nothing installed answers to', () {
      expect(read().sourceFor('dev.test.swayve.absent'), isNull);
    });

    test('reads capabilities from the manifest, so canSearch cannot drift', () {
      install(
        'dev.test.swayve.one',
        capabilities: const ['catalog', 'artwork'],
        source: const {'sourceId': 'fixture_service'},
      );

      final source = read().sourceFor('dev.test.swayve.one')!;
      expect(source.canSearch, isFalse);
      expect(source.capabilities, {
        SwayveCapability.catalog,
        SwayveCapability.artwork,
      });
    });
  });

  group('declaredSources', () {
    test('lists only the plugins that said they were sources', () {
      install(
        'dev.test.swayve.one',
        source: const {'sourceId': 'one_service'},
      );
      install('dev.test.swayve.two');
      install(
        'dev.test.swayve.three',
        source: const {'sourceId': 'three_service'},
      );

      expect(
        read().declaredSources.map((entry) => entry.source.sourceId),
        ['one_service', 'three_service'],
      );
      expect(
        read().declaredSources.map((entry) => entry.plugin.id),
        ['dev.test.swayve.one', 'dev.test.swayve.three'],
      );
    });

    test('is empty when nothing installed declared one', () {
      install('dev.test.swayve.one');
      expect(read().declaredSources, isEmpty);
    });
  });
}
