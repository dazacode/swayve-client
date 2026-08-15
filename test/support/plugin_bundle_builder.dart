import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

/// Builds a `.swayveplugin`-shaped archive in memory, for tests that need a
/// bundle whose contents they control precisely — a manifest that names a
/// plugin no build has compiled, or an `integrity.json` that deliberately
/// doesn't match, without depending on a real bundle for anything but the
/// happy path.
///
/// Mirrors the real packaging tool's rules closely enough that a bundle built
/// with every knob left at its default passes `readPluginBundleBytes`: sha256
/// per file, the same canonical `"<path>\n<sha256>\n"` digest input sorted
/// byte-wise, `integrity.json` and `signature.json` excluded from their own
/// hash set.
Uint8List buildTestPluginBundle({
  required Map<String, Object?> manifest,
  Map<String, String> extraFiles = const {},
  bool corruptDigest = false,
  bool omitIntegrity = false,
  bool omitSignature = false,
  bool signed = false,
}) {
  final files = <String, List<int>>{
    'plugin.json': utf8.encode(jsonEncode(manifest)),
    for (final entry in extraFiles.entries)
      entry.key: utf8.encode(entry.value),
  };

  final hashes = <String, String>{
    for (final entry in files.entries)
      entry.key: sha256.convert(entry.value).toString(),
  };

  final sortedPaths = hashes.keys.toList()..sort(_compareBytewise);
  final digestInput = StringBuffer();
  for (final path in sortedPaths) {
    digestInput
      ..write(path)
      ..write('\n')
      ..write(hashes[path])
      ..write('\n');
  }
  var digest = sha256.convert(utf8.encode(digestInput.toString())).toString();
  if (corruptDigest) {
    digest = digest.startsWith('00') ? digest.replaceRange(0, 2, 'ff')
                                      : digest.replaceRange(0, 2, '00');
  }

  final archive = Archive();
  void add(String name, List<int> bytes) =>
      archive.addFile(ArchiveFile(name, bytes.length, bytes));

  for (final entry in files.entries) {
    add(entry.key, entry.value);
  }
  if (!omitIntegrity) {
    add(
      'integrity.json',
      utf8.encode(jsonEncode({
        'algorithm': 'sha256',
        'files': hashes,
        'digest': digest,
      })),
    );
  }
  if (!omitSignature) {
    add(
      'signature.json',
      utf8.encode(jsonEncode({
        'signed': signed,
        'algorithm': signed ? 'ed25519' : 'none',
      })),
    );
  }

  final encoded = ZipEncoder().encode(archive);
  if (encoded == null) {
    throw StateError('ZipEncoder failed to encode the test fixture bundle.');
  }
  return Uint8List.fromList(encoded);
}

/// A manifest that passes every compatibility check on whatever machine the
/// test happens to run on: it declares every platform the SDK knows and a
/// `minimumSwayveVersion` low enough to never exceed the running build's
/// `kAppVersion`.
Map<String, Object?> testManifest({
  String id = 'dev.test.swayve.fixture',
  String name = 'Fixture Plugin',
  String version = '0.1.0',
  String entrypoint = 'fixture',
  int swayvePluginApi = 1,
  List<String> capabilities = const [],
  List<String> permissions = const [],
}) => {
      'schemaVersion': 1,
      'id': id,
      'name': name,
      'description': 'A manifest built for tests.',
      'version': version,
      'author': {'name': 'Test'},
      'license': 'Apache-2.0',
      'swayvePluginApi': swayvePluginApi,
      'minimumSwayveVersion': '0.0.1',
      'runtime': 'compiled',
      'platforms': ['android', 'ios', 'windows', 'macos', 'linux'],
      'capabilities': capabilities,
      'permissions': permissions,
      'entrypoint': entrypoint,
    };

int _compareBytewise(String a, String b) {
  final left = utf8.encode(a);
  final right = utf8.encode(b);
  final shared = left.length < right.length ? left.length : right.length;
  for (var i = 0; i < shared; i++) {
    if (left[i] != right[i]) return left[i] - right[i];
  }
  return left.length - right.length;
}
