/// Reads a `.swayveplugin` bundle and turns it into a verified manifest, or a
/// clear reason it can't be trusted.
///
/// This is an untrusted file from outside the app — downloaded, shared, or
/// picked off disk — so nothing here is allowed to throw a raw exception at
/// the UI. Every failure comes back as a plain sentence a person can read.
///
/// The rules are a client-idiomatic port of the checks the plugin tooling
/// itself runs before publishing a bundle (see
/// `swayve-plugins/tools/verify_package.dart` and
/// `swayve-plugins/lib/src/verifier.dart`): path safety first, size caps
/// second, checksums third, then the manifest itself.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../app_info.dart';

/// Largest single member, uncompressed. Matches the plugin tooling's own cap.
const int kPluginBundleMaxEntryBytes = 64 * 1024 * 1024;

/// Largest whole bundle, uncompressed.
const int kPluginBundleMaxTotalBytes = 256 * 1024 * 1024;

/// Largest number of members.
const int kPluginBundleMaxEntryCount = 10000;

const String _manifestMember = 'plugin.json';
const String _integrityMember = 'integrity.json';
const String _signatureMember = 'signature.json';
const String _digestAlgorithm = 'sha256';

/// What a `plugin.json` says about itself, once it has passed verification.
///
/// Holds only what the client actually needs — the settings screen, the
/// compatibility check and the permission grant at import time — plus [raw]
/// for whatever else a future pass wants without re-parsing the bundle.
class PluginManifest {
  const PluginManifest({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.swayvePluginApi,
    required this.minimumSwayveVersion,
    required this.platforms,
    required this.capabilities,
    required this.permissions,
    required this.entrypoint,
    required this.raw,
    this.source,
  });

  final String id;
  final String name;
  final String version;
  final String description;
  final int swayvePluginApi;
  final String minimumSwayveVersion;

  /// The platforms this plugin declares support for, in manifest spelling
  /// (`android`, `ios`, `windows`, `macos`, `linux`).
  final List<String> platforms;

  /// Declared capabilities, in manifest spelling (e.g. `search`, `catalog`).
  final List<String> capabilities;

  /// Declared permissions, in manifest spelling (e.g. `network`).
  final List<String> permissions;

  /// The plugin's factory function name, matching a `SwayvePluginFactory` in
  /// `compiled_plugins.dart`.
  final String entrypoint;

  /// The whole decoded `plugin.json`, for persisting into `manifest_json` and
  /// for anything a later pass needs that isn't modelled above.
  final Map<String, Object?> raw;

  /// What this plugin says it is *as a place a query can be sent* — its name in
  /// a source row, the glyph beside it, what it can be asked for — or null when
  /// the manifest declared no `source` block.
  ///
  /// Null is the ordinary answer and always will be. Every manifest written
  /// before the block existed lacks it, and a plugin that only enriches what
  /// the app already holds is entitled to lack it forever: a lyrics provider is
  /// not somewhere anybody searches. Nothing here fills the gap in with a guess
  /// — the search layer composes a source from what it has, and a plugin that
  /// declared nothing simply contributes nothing to that composition rather
  /// than contributing an invented claim.
  ///
  /// Read here rather than left to a later pass because the import screen needs
  /// it before the plugin has ever run: the whole point of declaring a source
  /// in the manifest instead of at runtime is that somebody deciding whether to
  /// install a plugin can be shown what it will add.
  final SwayveSourceDescriptor? source;

  /// The permissions this manifest declares, as SDK enum values.
  ///
  /// An unrecognised wire string is dropped rather than thrown over — a
  /// manifest that named a permission this build's SDK doesn't know about
  /// would otherwise crash the whole import instead of simply not granting
  /// something nothing here can enforce anyway.
  Set<SwayvePermission> get permissionSet => {
    for (final wire in permissions) ?SwayvePermission.fromWire(wire),
  };

  /// The capabilities this manifest declares, as SDK enum values.
  Set<SwayveCapability> get capabilitySet => {
    for (final wire in capabilities) ?SwayveCapability.fromWire(wire),
  };
}

/// The outcome of reading a bundle: either a verified [manifest], or a
/// human-readable [error] explaining why it was rejected.
class PluginBundleReadResult {
  const PluginBundleReadResult.success({
    required PluginManifest manifest,
    required bool signed,
  }) : manifest = manifest,
       signed = signed,
       error = null;

  const PluginBundleReadResult.failure(String error)
    : manifest = null,
      signed = false,
      error = error;

  final PluginManifest? manifest;

  /// Whether `signature.json` declared this bundle signed.
  ///
  /// Meaningful only when [isSuccess] — an unverified bundle's signature
  /// claim isn't worth reporting.
  final bool signed;

  /// A plain-English reason the bundle was rejected, or `null` on success.
  final String? error;

  bool get isSuccess => manifest != null;
}

/// Reads and verifies the `.swayveplugin` bundle at [filePath].
Future<PluginBundleReadResult> readPluginBundleFile(String filePath) async {
  final Uint8List bytes;
  try {
    bytes = await File(filePath).readAsBytes();
  } catch (_) {
    return const PluginBundleReadResult.failure('That file could not be read.');
  }
  return readPluginBundleBytes(bytes);
}

/// Reads and verifies a `.swayveplugin` bundle already in memory.
///
/// Pure and synchronous, so tests can hand it a hand-corrupted byte array
/// without touching disk.
PluginBundleReadResult readPluginBundleBytes(Uint8List bytes) {
  final decoder = ZipDecoder();
  final Archive archive;
  try {
    archive = decoder.decodeBytes(bytes);
  } catch (_) {
    return const PluginBundleReadResult.failure(
      'This is not a readable Swayve plugin bundle.',
    );
  }

  final headers = decoder.directory.fileHeaders;
  if (headers.isEmpty) {
    return const PluginBundleReadResult.failure('This bundle is empty.');
  }
  if (headers.length > kPluginBundleMaxEntryCount) {
    return const PluginBundleReadResult.failure(
      'This bundle has too many files inside it.',
    );
  }

  // Every entry is checked for path safety and size before any content is
  // touched — a hostile bundle is rejected without a single byte of it being
  // inflated.
  var totalBytes = 0;
  for (final header in headers) {
    final name = header.filename;
    final size = header.uncompressedSize ?? 0;
    final externalAttributes = header.externalFileAttributes ?? 0;

    if (_isSymlinkMode(externalAttributes)) {
      return const PluginBundleReadResult.failure(
        'This bundle contains a symbolic link, which is not allowed.',
      );
    }
    if (_isUnsafePath(name) || !_staysInsideRoot(name)) {
      return const PluginBundleReadResult.failure(
        'This bundle contains an unsafe file path.',
      );
    }
    if (size > kPluginBundleMaxEntryBytes) {
      return const PluginBundleReadResult.failure(
        'This bundle contains a file that is too large.',
      );
    }
    totalBytes += size;
  }
  if (totalBytes > kPluginBundleMaxTotalBytes) {
    return const PluginBundleReadResult.failure('This bundle is too large.');
  }

  final members = <String, Uint8List>{};
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final content = file.content;
    final data = content is List<int>
        ? Uint8List.fromList(content)
        : Uint8List(0);
    if (data.length > kPluginBundleMaxEntryBytes) {
      return const PluginBundleReadResult.failure(
        'This bundle contains a file that is too large.',
      );
    }
    members[_canonicalPath(file.name)] = data;
  }

  for (final required in const [
    _manifestMember,
    _integrityMember,
    _signatureMember,
  ]) {
    if (!members.containsKey(required)) {
      return PluginBundleReadResult.failure(
        'This bundle is missing its $required file.',
      );
    }
  }

  final manifestJsonResult = _decodeJsonObject(members[_manifestMember]!);
  if (manifestJsonResult == null) {
    return const PluginBundleReadResult.failure(
      "This bundle's plugin.json is not valid.",
    );
  }

  final integrityError = _checkIntegrity(members);
  if (integrityError != null) {
    return PluginBundleReadResult.failure(integrityError);
  }

  final signedResult = _readSignedFlag(members[_signatureMember]!);
  if (signedResult == null) {
    return const PluginBundleReadResult.failure(
      "This bundle's signature.json is not valid.",
    );
  }

  final manifestResult = parsePluginManifest(manifestJsonResult);
  if (manifestResult.error != null) {
    return PluginBundleReadResult.failure(manifestResult.error!);
  }

  return PluginBundleReadResult.success(
    manifest: manifestResult.manifest!,
    signed: signedResult,
  );
}

// --------------------------------------------------------------- integrity

/// Verifies `integrity.json` against the bundle's actual contents, returning
/// a failure reason or `null` when everything checks out.
String? _checkIntegrity(Map<String, Uint8List> members) {
  final decoded = _decodeJsonObject(members[_integrityMember]!);
  if (decoded == null) {
    return "This bundle's integrity.json is not valid.";
  }
  if (decoded['algorithm'] != _digestAlgorithm) {
    return 'This bundle uses a checksum algorithm this build does not '
        'support.';
  }
  final filesEntry = decoded['files'];
  if (filesEntry is! Map) {
    return "This bundle's integrity.json is malformed.";
  }
  final recordedDigest = decoded['digest'];
  if (recordedDigest is! String) {
    return "This bundle's integrity.json is malformed.";
  }

  final actualHashes = <String, String>{
    for (final entry in members.entries)
      if (entry.key != _integrityMember && entry.key != _signatureMember)
        entry.key: sha256.convert(entry.value).toString(),
  };

  for (final entry in filesEntry.entries) {
    final path = entry.key;
    if (path is! String) continue;
    final actual = actualHashes[path];
    if (actual == null) {
      return "This bundle's integrity.json lists a file that isn't in the "
          'bundle.';
    }
    if (actual != entry.value) {
      return "The bundle's contents do not match its declared checksums.";
    }
  }
  for (final path in actualHashes.keys) {
    if (!filesEntry.containsKey(path)) {
      return "This bundle contains a file that isn't listed in its "
          'integrity.json.';
    }
  }

  final computed = sha256
      .convert(utf8.encode(_canonicalDigestInput(actualHashes)))
      .toString();
  if (computed != recordedDigest) {
    return "The bundle's contents do not match its declared checksums.";
  }
  return null;
}

/// The canonical string the bundle digest is taken over:
/// `"<path>\n<sha256>\n"` per file, sorted byte-wise ascending, matching the
/// packaging tool's own `canonicalDigestInput` exactly so the two digests
/// agree.
String _canonicalDigestInput(Map<String, String> fileHashes) {
  final paths = fileHashes.keys.toList()..sort(_compareBundlePaths);
  final buffer = StringBuffer();
  for (final path in paths) {
    buffer
      ..write(path)
      ..write('\n')
      ..write(fileHashes[path])
      ..write('\n');
  }
  return buffer.toString();
}

int _compareBundlePaths(String a, String b) {
  final left = utf8.encode(a);
  final right = utf8.encode(b);
  final shared = left.length < right.length ? left.length : right.length;
  for (var i = 0; i < shared; i++) {
    if (left[i] != right[i]) return left[i] - right[i];
  }
  return left.length - right.length;
}

// --------------------------------------------------------------- signature

/// Reads `signature.json`'s `signed` flag. Returns `null` if the document
/// isn't valid JSON at all — an unsigned bundle is a legitimate `false`, not
/// a parse failure.
bool? _readSignedFlag(Uint8List raw) {
  final decoded = _decodeJsonObject(raw);
  if (decoded == null) return null;
  return decoded['signed'] == true;
}

// ---------------------------------------------------------------- manifest

/// A `plugin.json` read on its own: either the [manifest] it describes, or a
/// plain-English [error] saying why it cannot be used here.
class PluginManifestParseResult {
  const PluginManifestParseResult.success(this.manifest) : error = null;
  const PluginManifestParseResult.failure(this.error) : manifest = null;

  final PluginManifest? manifest;
  final String? error;
}

/// Reads a decoded `plugin.json`, applying every compatibility rule a bundle's
/// manifest is held to.
///
/// Public because a bundle is not the only place a manifest arrives from any
/// more: `plugin_repository.dart` reads one straight out of a repository's
/// tree, where there is no zip to verify and nothing else to check it against.
/// Both paths must agree on what a usable manifest is — a schema this build
/// understands, an api level it implements, a platform it runs on and a
/// version of the app that is at least what the plugin asks for — so they run
/// the same function rather than two readings of the same rules.
PluginManifestParseResult parsePluginManifest(Map<String, Object?> json) {
  // Only a *newer* schemaVersion is rejected, the same shape as the
  // `swayvePluginApi` check below — see `swayve-plugins`' own
  // `ManifestRules.checkCompatibility` for the reasoning this mirrors: the
  // format only ever widens (a new optional capability, a new optional
  // field), so a build that understands version 2 reads a version 1
  // manifest exactly as a v1 build would. A manifest with no schemaVersion
  // at all predates the field and reads as version 1.
  final schemaVersion = json['schemaVersion'];
  final schemaLevel = schemaVersion is int ? schemaVersion : 1;
  if (schemaLevel > kSwayveManifestSchemaVersion) {
    return const PluginManifestParseResult.failure(
      'This plugin was built for a version of the manifest format this '
      'app does not understand.',
    );
  }

  final id = json['id'];
  final name = json['name'];
  final version = json['version'];
  final entrypoint = json['entrypoint'];
  if (id is! String ||
      id.isEmpty ||
      name is! String ||
      name.isEmpty ||
      version is! String ||
      version.isEmpty ||
      entrypoint is! String ||
      entrypoint.isEmpty) {
    return const PluginManifestParseResult.failure(
      "This bundle's plugin.json is missing required fields.",
    );
  }

  final apiLevel = json['swayvePluginApi'];
  final swayvePluginApi = apiLevel is int ? apiLevel : 1;
  if (swayvePluginApi > kSwayvePluginApiVersion) {
    return PluginManifestParseResult.failure(
      '$name requires a newer version of Swayve.',
    );
  }

  final platforms =
      (json['platforms'] as List<Object?>?)?.whereType<String>().toList(
        growable: false,
      ) ??
      const <String>[];
  final currentPlatform = _currentPlatformWireName();
  if (currentPlatform == null || !platforms.contains(currentPlatform)) {
    return PluginManifestParseResult.failure(
      'This bundle was built for ${platforms.join(', ')} but this device '
      'is ${currentPlatform ?? 'not supported'}.',
    );
  }

  final minimumSwayveVersion = json['minimumSwayveVersion'];
  final minVersion = minimumSwayveVersion is String
      ? minimumSwayveVersion
      : '0.0.0';
  if (compareVersions(minVersion, kAppVersion) > 0) {
    return PluginManifestParseResult.failure(
      '$name requires Swayve $minVersion or newer.',
    );
  }

  final capabilities =
      (json['capabilities'] as List<Object?>?)?.whereType<String>().toList(
        growable: false,
      ) ??
      const <String>[];
  final permissions =
      (json['permissions'] as List<Object?>?)?.whereType<String>().toList(
        growable: false,
      ) ??
      const <String>[];
  final description = json['description'];

  // Read through the SDK's own forgiving reader rather than picked apart here,
  // so that the host and the plugins agree on what a `source` block means by
  // running the same code rather than by two readings of one paragraph. It
  // answers null for anything unusable and drops a content type it has never
  // heard of instead of throwing, which is exactly the contract this function
  // is held to: nothing about an untrusted manifest may reach the UI as an
  // exception, and a plugin built against a later SDK naming a fifth kind of
  // content is describing reach this build could not offer anyway. Losing the
  // whole source over one word in a list would cost the four kinds it does
  // understand.
  final source = SwayveSourceDescriptor.fromManifest(
    json['source'],
    capabilities: capabilities,
  );

  return PluginManifestParseResult.success(
    PluginManifest(
      id: id,
      name: name,
      version: version,
      description: description is String ? description : '',
      swayvePluginApi: swayvePluginApi,
      minimumSwayveVersion: minVersion,
      platforms: platforms,
      capabilities: capabilities,
      permissions: permissions,
      entrypoint: entrypoint,
      raw: json,
      source: source,
    ),
  );
}

/// This device's platform, in manifest spelling — or `null` on a platform the
/// manifest vocabulary has no word for (the web, tests run headless, etc.).
String? _currentPlatformWireName() {
  if (Platform.isAndroid) return SwayvePlatform.android.wireName;
  if (Platform.isIOS) return SwayvePlatform.ios.wireName;
  if (Platform.isWindows) return SwayvePlatform.windows.wireName;
  if (Platform.isMacOS) return SwayvePlatform.macos.wireName;
  if (Platform.isLinux) return SwayvePlatform.linux.wireName;
  return null;
}

// ------------------------------------------------------------------ shared

Map<String, Object?>? _decodeJsonObject(Uint8List raw) {
  try {
    final decoded = jsonDecode(utf8.decode(raw));
    return decoded is Map<String, Object?> ? decoded : null;
  } on FormatException {
    return null;
  }
}

/// Whether unix mode bits mark a zip entry as a symbolic link, read straight
/// off the external attributes rather than trusted to a decoder heuristic.
bool _isSymlinkMode(int externalAttributes) =>
    (externalAttributes >> 16) & 0xf000 == 0xa000;

bool _isUnsafePath(String path) {
  if (path.isEmpty) return true;
  for (final code in path.codeUnits) {
    if (code < 0x20 || code == 0x7f) return true;
  }
  if (path.contains('\\')) return true;
  if (_drivePattern.hasMatch(path) || path.startsWith('//')) return true;
  if (path.startsWith('/')) return true;
  if (path.split(RegExp(r'[/\\]')).contains('..')) return true;
  return false;
}

final RegExp _drivePattern = RegExp(r'^[A-Za-z]:');

/// The notional directory a bundle would be unpacked into, for the
/// containment check. Nothing is ever actually written here — this bundle
/// reader only reads members into memory — but "does this path stay inside
/// somewhere" is not a question a path can answer without a somewhere.
const String _virtualExtractionRoot = '/swayve/plugins/pending';

bool _staysInsideRoot(String entryPath) {
  final entry = entryPath.replaceAll('\\', '/');
  if (entry.isEmpty || p.posix.isAbsolute(entry)) return false;
  final resolved = p.posix.normalize(
    p.posix.join(_virtualExtractionRoot, entry),
  );
  return p.posix.isWithin(_virtualExtractionRoot, resolved);
}

String _canonicalPath(String entryPath) {
  final posixPath = entryPath.replaceAll('\\', '/');
  final parts = posixPath.split('/').where((s) => s.isNotEmpty && s != '.');
  return parts.join('/');
}
