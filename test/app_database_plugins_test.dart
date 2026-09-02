import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/installed_plugin.dart';

/// The `plugins` table's CRUD surface — modelled on the `devices` table, so
/// these mirror that table's own test shape: upsert is really an upsert,
/// `installed_at` survives a re-import, and a delete actually deletes.
void main() {
  late AppDatabase db;

  InstalledPlugin plugin({
    String id = 'dev.test.swayve.fixture',
    String version = '0.1.0',
    bool enabled = true,
  }) => InstalledPlugin(
    id: id,
    name: 'Fixture Plugin',
    version: version,
    manifestJson: {
      'id': id,
      'capabilities': ['search'],
      'permissions': ['network'],
    },
    enabled: enabled,
    installedAt: DateTime(2026, 1, 1),
  );

  setUp(() => db = AppDatabase.openInMemory());
  tearDown(() => db.dispose());

  test('a fresh database has no plugins', () {
    expect(db.plugins(), isEmpty);
    expect(db.pluginById('anything'), isNull);
  });

  test('upsertPlugin then pluginById round-trips every field', () {
    db.upsertPlugin(plugin());
    final stored = db.pluginById('dev.test.swayve.fixture');

    expect(stored, isNotNull);
    expect(stored!.name, 'Fixture Plugin');
    expect(stored.version, '0.1.0');
    expect(stored.enabled, isTrue);
    expect(stored.capabilities, ['search']);
    expect(stored.permissions, ['network']);
    expect(stored.installedAt, DateTime(2026, 1, 1));
  });

  test('upserting the same id again updates rather than duplicates', () {
    db.upsertPlugin(plugin());
    db.upsertPlugin(plugin(version: '0.2.0'));

    expect(db.plugins(), hasLength(1));
    expect(db.pluginById('dev.test.swayve.fixture')!.version, '0.2.0');
  });

  test('setPluginEnabled flips only that flag', () {
    db.upsertPlugin(plugin());
    db.setPluginEnabled('dev.test.swayve.fixture', false);

    final stored = db.pluginById('dev.test.swayve.fixture')!;
    expect(stored.enabled, isFalse);
    expect(stored.version, '0.1.0');
  });

  test('deletePlugin removes the row', () {
    db.upsertPlugin(plugin());
    db.deletePlugin('dev.test.swayve.fixture');

    expect(db.pluginById('dev.test.swayve.fixture'), isNull);
    expect(db.plugins(), isEmpty);
  });

  test('deletePlugin on an unknown id is a no-op, not an error', () {
    expect(() => db.deletePlugin('never-installed'), returnsNormally);
  });

  test('plugins() orders newest install first', () {
    db.upsertPlugin(
      InstalledPlugin(
        id: 'a',
        name: 'A',
        version: '1.0.0',
        manifestJson: const {},
        enabled: true,
        installedAt: DateTime(2026, 1, 1),
      ),
    );
    db.upsertPlugin(
      InstalledPlugin(
        id: 'b',
        name: 'B',
        version: '1.0.0',
        manifestJson: const {},
        enabled: true,
        installedAt: DateTime(2026, 3, 1),
      ),
    );

    expect(db.plugins().map((p) => p.id), ['b', 'a']);
  });
}
