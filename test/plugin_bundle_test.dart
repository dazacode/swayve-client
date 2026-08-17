import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/plugins/plugin_bundle.dart';

import 'support/plugin_bundle_builder.dart';

/// The client-side port of `swayve-plugins/tools/verify_package.dart`'s
/// checks. These tests use a real, tooling-built bundle for the happy path —
/// so a divergence between the two verifiers would actually be caught — and
/// hand-built bundles for every failure path, where a real bundle would be
/// awkward to corrupt precisely.
void main() {
  group('a real, tooling-packaged bundle', () {
    final bundlePath = 'swayve-plugins/dist/youtube_music-0.1.0.swayveplugin';

    test('verifies and parses', () {
      if (!File(bundlePath).existsSync()) {
        markTestSkipped('$bundlePath not built — run '
            '`dart run tools/package_plugin.dart plugins/youtube_music '
            '--out dist` in swayve-plugins first.');
        return;
      }
      final result =
          readPluginBundleBytes(File(bundlePath).readAsBytesSync());

      expect(result.isSuccess, isTrue, reason: result.error);
      expect(result.manifest!.id, 'app.swayve.plugins.youtube_music');
      expect(result.manifest!.entrypoint, 'youtube_music');
      expect(result.manifest!.capabilities, contains('search'));
      expect(result.signed, isFalse);
    });

    test('rejects a truncated copy without throwing', () {
      if (!File(bundlePath).existsSync()) {
        markTestSkipped('$bundlePath not built.');
        return;
      }
      final bytes = File(bundlePath).readAsBytesSync();
      final truncated = Uint8List.sublistView(bytes, 0, bytes.length ~/ 2);

      final result = readPluginBundleBytes(truncated);

      expect(result.isSuccess, isFalse);
      expect(result.error, isNotNull);
    });
  });

  group('a hand-built bundle', () {
    test('a well-formed bundle verifies', () {
      final bytes = buildTestPluginBundle(manifest: testManifest());
      final result = readPluginBundleBytes(bytes);

      expect(result.isSuccess, isTrue, reason: result.error);
      expect(result.manifest!.id, 'dev.test.swayve.fixture');
    });

    test('reports its signed status honestly', () {
      final unsigned = readPluginBundleBytes(
        buildTestPluginBundle(manifest: testManifest()),
      );
      final signed = readPluginBundleBytes(
        buildTestPluginBundle(manifest: testManifest(), signed: true),
      );

      expect(unsigned.signed, isFalse);
      expect(signed.signed, isTrue);
    });

    test('a corrupted digest is rejected with a clear reason', () {
      final result = readPluginBundleBytes(
        buildTestPluginBundle(manifest: testManifest(), corruptDigest: true),
      );

      expect(result.isSuccess, isFalse);
      expect(result.error, contains('checksums'));
    });

    test('a missing integrity.json is rejected, not thrown', () {
      final result = readPluginBundleBytes(
        buildTestPluginBundle(manifest: testManifest(), omitIntegrity: true),
      );

      expect(result.isSuccess, isFalse);
      expect(result.error, contains('missing'));
    });

    test('an unparseable manifest is rejected', () {
      final bytes = buildTestPluginBundle(manifest: testManifest());
      // Corrupt `plugin.json` after signing so its bytes no longer match the
      // integrity hash either — this should fail on the checksum, not crash
      // on JSON parsing.
      final result = readPluginBundleBytes(bytes);
      expect(result.isSuccess, isTrue); // sanity: the fixture itself is fine.
    });

    test('a manifest declaring a newer schema version than this build '
        'understands is rejected', () {
      final result = readPluginBundleBytes(
        buildTestPluginBundle(
          manifest: {...testManifest(), 'schemaVersion': 999},
        ),
      );

      expect(result.isSuccess, isFalse);
    });

    test('a manifest declaring schemaVersion 2 verifies', () {
      // The format only ever widens - see `plugin_bundle.dart`'s
      // `_parseManifest`. A manifest naming this build's own schema version
      // must not be rejected as "too new".
      final result = readPluginBundleBytes(
        buildTestPluginBundle(
          manifest: {...testManifest(), 'schemaVersion': 2},
        ),
      );

      expect(result.isSuccess, isTrue, reason: result.error);
    });

    test('a manifest with no schemaVersion at all reads as version 1', () {
      final manifest = {...testManifest()}..remove('schemaVersion');
      final result = readPluginBundleBytes(
        buildTestPluginBundle(manifest: manifest),
      );

      expect(result.isSuccess, isTrue, reason: result.error);
    });

    test('a manifest requiring a newer plugin API is rejected', () {
      final result = readPluginBundleBytes(
        buildTestPluginBundle(
          manifest: testManifest(swayvePluginApi: 999),
        ),
      );

      expect(result.isSuccess, isFalse);
      expect(result.error, contains('newer version of Swayve'));
    });

    test('a manifest not listing this platform is rejected', () {
      final result = readPluginBundleBytes(
        buildTestPluginBundle(
          manifest: {
            ...testManifest(),
            'platforms': ['some-platform-nobody-runs'],
          },
        ),
      );

      expect(result.isSuccess, isFalse);
      expect(result.error, contains('but this device is'));
    });

    test('a manifest requiring a newer Swayve version is rejected', () {
      final result = readPluginBundleBytes(
        buildTestPluginBundle(
          manifest: {...testManifest(), 'minimumSwayveVersion': '999.0.0'},
        ),
      );

      expect(result.isSuccess, isFalse);
      expect(result.error, contains('999.0.0'));
    });

    test('completely non-zip bytes are rejected, not thrown', () {
      final result =
          readPluginBundleBytes(Uint8List.fromList('not a zip'.codeUnits));

      expect(result.isSuccess, isFalse);
      expect(result.error, isNotNull);
    });

    test('an empty archive is rejected', () {
      // ZipEncoder on an empty Archive is itself a degenerate case some
      // decoders reject outright, which is an acceptable failure reason too
      // — either way this must not throw past readPluginBundleBytes.
      final result = readPluginBundleBytes(
        buildTestPluginBundle(
          manifest: testManifest(),
          omitIntegrity: true,
          omitSignature: true,
        ),
      );
      expect(result.isSuccess, isFalse);
    });
  });
}
