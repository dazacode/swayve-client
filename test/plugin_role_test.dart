import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/installed_plugin.dart';
import 'package:music_sync/core/plugins/plugin_role.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

InstalledPlugin _installed(List<String> capabilities) => InstalledPlugin(
  id: 'app.swayve.test',
  name: 'Test',
  version: '1.0.0',
  manifestJson: <String, Object?>{'capabilities': capabilities},
  enabled: true,
  installedAt: DateTime(2026),
);

void main() {
  group('pluginRoleOf', () {
    test('anything that brings music is a source', () {
      for (final capability in kSourceCapabilities) {
        expect(
          pluginRoleOf([capability.wireName]),
          PluginRole.source,
          reason: '${capability.wireName} brings music into the app',
        );
      }
    });

    test('a visuals-only provider is an add-on', () {
      expect(
        pluginRoleOf([SwayveCapability.visuals.wireName]),
        PluginRole.addon,
      );
    });

    test('lyrics, artwork, metadata and scrobbling are add-ons', () {
      const decorations = <SwayveCapability>[
        SwayveCapability.lyrics,
        SwayveCapability.artwork,
        SwayveCapability.metadata,
        SwayveCapability.metadataSearch,
        SwayveCapability.scrobbling,
      ];
      for (final capability in decorations) {
        expect(
          pluginRoleOf([capability.wireName]),
          PluginRole.addon,
          reason: '${capability.wireName} answers about music already here',
        );
      }
    });

    test('search alone does not promote a look-up service to a source', () {
      // A query box is a door onto a catalogue, not a catalogue. See
      // [kSourceCapabilities].
      expect(
        pluginRoleOf([SwayveCapability.search.wireName]),
        PluginRole.addon,
      );
    });

    test('one source capability among decorations is enough', () {
      expect(
        pluginRoleOf([
          SwayveCapability.lyrics.wireName,
          SwayveCapability.visuals.wireName,
          SwayveCapability.streaming.wireName,
        ]),
        PluginRole.source,
      );
    });

    test('a plugin declaring nothing brings no music, so it is an add-on', () {
      expect(pluginRoleOf(const <String>[]), PluginRole.addon);
    });

    test('an unrecognised capability never counts as a source', () {
      expect(pluginRoleOf(const ['teleportation']), PluginRole.addon);
    });
  });

  group('InstalledPlugin.role', () {
    test('reads the stored manifest', () {
      expect(_installed(['visuals']).role, PluginRole.addon);
      expect(_installed(['streaming']).role, PluginRole.source);
    });

    test('a manifest with no capabilities list is an add-on', () {
      final plugin = InstalledPlugin(
        id: 'app.swayve.test',
        name: 'Test',
        version: '1.0.0',
        manifestJson: const <String, Object?>{},
        enabled: true,
        installedAt: DateTime(2026),
      );
      expect(plugin.capabilities, isEmpty);
      expect(plugin.role, PluginRole.addon);
    });

    test('a disabled add-on is still an add-on', () {
      final plugin = InstalledPlugin(
        id: 'app.swayve.plugins.visuals',
        name: 'Moving Visuals',
        version: '0.1.0',
        manifestJson: const <String, Object?>{
          'capabilities': <String>['visuals'],
        },
        enabled: false,
        installedAt: DateTime(2026),
      );
      expect(plugin.role, PluginRole.addon);
    });
  });

  group('section titles', () {
    test('are the plural headings the list draws', () {
      expect(PluginRole.source.sectionTitle, 'Sources');
      expect(PluginRole.addon.sectionTitle, 'Add-ons');
    });
  });
}
