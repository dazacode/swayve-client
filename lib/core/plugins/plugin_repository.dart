/// Finding a plugin in a public GitHub repository, so that adding one is a
/// pasted link rather than a download, a file manager and a picker.
///
/// ## What this fetches, and what it deliberately does not
///
/// A plugin is two separate things. There is its **manifest** — the id, the
/// version, the capabilities it registers and the permissions it asks for —
/// and there is its **code**. This fetches the first and never the second.
///
/// That is not a shortcut, it is the runtime this app has: `runtime: compiled`
/// plugins ship as Dart linked into the build (see `compiled_plugins.dart`),
/// and the only thing that can ever run is a factory this build was compiled
/// against. A repository could hand over a gigabyte of Dart and none of it
/// would execute. So what a repository is asked for is exactly what the file
/// picker was already being asked for — a manifest to show somebody before
/// they agree to it, and an id to look up.
///
/// The consequence worth stating plainly: pasting a repository whose plugin
/// this build has no compiled implementation of gets as far as the
/// confirmation and then says so, in `PluginManager`'s own words. Nothing is
/// half-installed.
///
/// ## Why a manifest on its own is accepted
///
/// A `.swayveplugin` bundle is a zip with checksums over its members, and
/// `plugin_bundle.dart` verifies every one of them. A repository is usually
/// not that: the first-party catalogue keeps `youtube_music/plugin.json` in
/// the tree and builds bundles at release time, so requiring a bundle would
/// mean the plugin repository somebody is actually looking at cannot be added
/// from its own address.
///
/// Both are read, bundles preferred where a repository publishes them. The
/// checksums in a bundle cover a payload this host does not execute, so what
/// they buy here is smaller than it looks — the manifest is the whole of what
/// either path produces, and it is shown for approval before anything is
/// granted either way. What neither path can be is silent: a manifest is only
/// ever fetched over TLS from `github.com`, and a repository that says nothing
/// is reported as saying nothing rather than guessed at.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../app_info.dart';
import 'plugin_bundle.dart';

/// Why a repository could not be turned into a plugin, in a sentence worth
/// showing.
class PluginRepositoryException implements Exception {
  const PluginRepositoryException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A repository somebody named, however they happened to write it down.
class GitHubRepoRef {
  const GitHubRepoRef({
    required this.owner,
    required this.repo,
    this.ref,
    this.path,
  });

  final String owner;
  final String repo;

  /// The branch, tag or commit named in the link, when it named one. Null
  /// means the repository's default branch — `HEAD` resolves to it without
  /// this having to ask which branch that is.
  final String? ref;

  /// The subdirectory named in the link, when it named one. A repository that
  /// holds several plugins can be pointed at just one of them.
  final String? path;

  String get slug => '$owner/$repo';

  /// The ref to address content by: whatever was named, or the default
  /// branch.
  String get resolvedRef => ref ?? 'HEAD';

  /// Reads [input] as a GitHub repository, or returns null when it is not one.
  ///
  /// Everything a person is plausibly holding when they mean "this plugin"
  /// parses: the browser address, the address of a subdirectory or of the
  /// `plugin.json` itself, the clone url, and the bare `owner/repo` that
  /// GitHub's own interface uses as a name.
  ///
  /// Anything on another host does not, and does not silently become a GitHub
  /// path either — a GitLab url is a clear "not this" rather than a request
  /// for `https://github.com/gitlab.com/...`.
  static GitHubRepoRef? parse(String input) {
    var text = input.trim();
    if (text.isEmpty) return null;

    // The clone url, in either spelling.
    text = text.replaceFirst(
      RegExp(r'^git\+?ssh://git@github\.com/', caseSensitive: false),
      '',
    );
    text = text.replaceFirst(
      RegExp(r'^git@github\.com:', caseSensitive: false),
      '',
    );
    text = text.replaceFirst(
      RegExp(r'^(https?://)?(www\.)?github\.com/', caseSensitive: false),
      '',
    );
    // A scheme still standing means another host entirely.
    if (text.contains('://') || text.contains('@')) return null;

    // Query strings and fragments are the browser's, not the repository's.
    text = text.split('?').first.split('#').first;

    final segments = text
        .split('/')
        .map((segment) => segment.trim())
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.length < 2) return null;

    final owner = segments[0];
    var repo = segments[1];
    if (repo.toLowerCase().endsWith('.git')) {
      repo = repo.substring(0, repo.length - 4);
    }
    if (!_namePattern.hasMatch(owner) || !_namePattern.hasMatch(repo)) {
      return null;
    }

    String? ref;
    String? path;
    // `/tree/<ref>/<dir>` and `/blob/<ref>/<file>` are what the browser puts
    // in the address bar once somebody has clicked into a repository, which
    // is exactly when they are most likely to copy it.
    if (segments.length >= 4 &&
        (segments[2] == 'tree' || segments[2] == 'blob')) {
      ref = segments[3];
      final rest = segments.sublist(4);
      // A link to the manifest itself means the directory holding it — the
      // file is what is fetched anyway, and scoping to the directory also
      // catches a bundle sitting beside it.
      if (rest.isNotEmpty && rest.last == _manifestFile) {
        rest.removeLast();
      }
      if (rest.isNotEmpty) path = rest.join('/');
    }

    return GitHubRepoRef(owner: owner, repo: repo, ref: ref, path: path);
  }

  static final RegExp _namePattern = RegExp(r'^[A-Za-z0-9._-]+$');
}

/// One plugin found in a repository.
class RepositoryPlugin {
  const RepositoryPlugin({
    required this.manifest,
    required this.location,
    required this.packaged,
    required this.signed,
  });

  final PluginManifest manifest;

  /// Where it was found, in the repository's own words — `youtube_music`, or
  /// `dist/youtube_music-0.1.0.swayveplugin`, or a release asset's name. Shown
  /// when a repository holds more than one and somebody has to choose.
  final String location;

  /// Whether this came from a verified `.swayveplugin` bundle rather than from
  /// a `plugin.json` in the tree.
  final bool packaged;

  /// Whether that bundle declared itself signed. Always false for a manifest
  /// read straight out of the tree, which carries no such claim.
  final bool signed;
}

/// Asks GitHub what plugins a repository publishes.
///
/// Unauthenticated throughout: every request is one a browser could make
/// against a public repository, and no token of the user's is ever wanted or
/// sent. A private repository is therefore indistinguishable from one that
/// does not exist, and is reported as the latter — which is what GitHub itself
/// answers.
class PluginRepositorySource {
  PluginRepositorySource({
    http.Client? httpClient,
    Uri? apiBase,
    Uri? rawBase,
  })  : _http = httpClient ?? http.Client(),
        _ownsClient = httpClient == null,
        _apiBase = apiBase ?? Uri.https('api.github.com', '/'),
        _rawBase = rawBase ?? Uri.https('raw.githubusercontent.com', '/');

  final http.Client _http;
  final bool _ownsClient;

  /// Overridable so tests can answer for GitHub without a network.
  final Uri _apiBase;
  final Uri _rawBase;

  static const Duration _timeout = Duration(seconds: 15);

  /// How many candidate files are actually fetched.
  ///
  /// A repository is listed in one request and then read one file at a time,
  /// so an unbounded scan of a large tree is a burst of requests against a
  /// public rate limit — sixty an hour for a device with no token, shared with
  /// the update check. A plugin repository holds a handful of plugins; a tree
  /// full of `plugin.json` files belongs to something else, and reading eight
  /// of them is enough to say so.
  static const int _maxManifests = 8;
  static const int _maxBundles = 4;

  /// The largest file this will pull down. Far below the bundle reader's own
  /// caps, because nothing legitimate here is close to it and the point is to
  /// stop reading early rather than to inflate something enormous and reject
  /// it afterwards.
  static const int _maxDownloadBytes = 32 * 1024 * 1024;

  static const String _userAgent = 'Swayve/$kAppVersion';

  /// Every plugin [input]'s repository publishes, best first.
  ///
  /// Throws [PluginRepositoryException] with a plain sentence when the
  /// repository cannot be read, holds no plugin, or holds only plugins this
  /// device cannot use — the last of those reports the manifest's own reason,
  /// since "built for android and ios" is a far more useful answer than "no
  /// plugin found".
  Future<List<RepositoryPlugin>> discover(String input) async {
    final repo = GitHubRepoRef.parse(input);
    if (repo == null) {
      throw const PluginRepositoryException(
        'That does not look like a GitHub repository. Paste a link like '
        'https://github.com/owner/repo.',
      );
    }

    final entries = await _tree(repo);
    final manifestPaths = <String>[];
    final bundlePaths = <String>[];
    for (final entry in entries) {
      if (entry.type != 'blob') continue;
      if (!_inScope(entry.path, repo.path)) continue;
      if (_basename(entry.path) == _manifestFile) {
        // Deep in a tree it is somebody else's `plugin.json` — a fixture, a
        // vendored copy, a test's expectations. A plugin's own sits at the
        // root or one directory down, which is what both first-party layouts
        // do and what the packaging tool expects.
        if (_depth(entry.path) <= 2) manifestPaths.add(entry.path);
      } else if (entry.path.endsWith(_bundleExtension)) {
        bundlePaths.add(entry.path);
      }
    }

    final found = <RepositoryPlugin>[];
    final rejections = <String>[];

    // Bundles first: where a repository publishes one it is the packaged,
    // checksummed answer, and it is what an id should be taken from when the
    // tree also holds the source manifest it was built out of.
    for (final path in bundlePaths.take(_maxBundles)) {
      final bytes = await _fetchBytes(_rawUri(repo, path));
      if (bytes == null) continue;
      final result = readPluginBundleBytes(bytes);
      if (result.manifest == null) {
        rejections.add(result.error!);
        continue;
      }
      found.add(
        RepositoryPlugin(
          manifest: result.manifest!,
          location: path,
          packaged: true,
          signed: result.signed,
        ),
      );
    }

    for (final path in manifestPaths.take(_maxManifests)) {
      final bytes = await _fetchBytes(_rawUri(repo, path));
      if (bytes == null) continue;
      final decoded = _decodeManifest(bytes);
      if (decoded == null) {
        rejections.add('$path is not a valid plugin manifest.');
        continue;
      }
      final result = parsePluginManifest(decoded);
      if (result.manifest == null) {
        rejections.add(result.error!);
        continue;
      }
      found.add(
        RepositoryPlugin(
          manifest: result.manifest!,
          // The directory, not the file: `youtube_music` is what the
          // repository calls this plugin, and `youtube_music/plugin.json` only
          // repeats a filename that is the same for every one of them.
          location: _dirname(path) ?? path,
          packaged: false,
          signed: false,
        ),
      );
    }

    // Only when the tree held nothing. A repository that builds its bundles in
    // CI has them on a release rather than in the tree, and that is one more
    // request rather than a second place to look every time.
    if (found.isEmpty) {
      for (final asset in await _releaseAssets(repo)) {
        final bytes = await _fetchBytes(asset.url);
        if (bytes == null) continue;
        final result = readPluginBundleBytes(bytes);
        if (result.manifest == null) {
          rejections.add(result.error!);
          continue;
        }
        found.add(
          RepositoryPlugin(
            manifest: result.manifest!,
            location: asset.name,
            packaged: true,
            signed: result.signed,
          ),
        );
      }
    }

    final plugins = _dedupe(found);
    if (plugins.isNotEmpty) return plugins;
    if (rejections.isNotEmpty) {
      throw PluginRepositoryException(rejections.first);
    }
    throw PluginRepositoryException(
      repo.path == null
          ? 'No Swayve plugin in ${repo.slug}. A plugin repository has a '
              'plugin.json, or a .swayveplugin bundle, in it.'
          : 'No Swayve plugin in ${repo.slug} under ${repo.path}.',
    );
  }

  /// One plugin per id, the packaged copy where a repository has both.
  ///
  /// A repository that keeps `youtube_music/plugin.json` in the tree *and*
  /// ships `dist/youtube_music-0.1.0.swayveplugin` built from it is describing
  /// one plugin twice, and offering somebody a choice between two spellings of
  /// the same thing is not a choice.
  List<RepositoryPlugin> _dedupe(List<RepositoryPlugin> found) {
    final byId = <String, RepositoryPlugin>{};
    for (final plugin in found) {
      final existing = byId[plugin.manifest.id];
      if (existing == null || (plugin.packaged && !existing.packaged)) {
        byId[plugin.manifest.id] = plugin;
      }
    }
    return byId.values.toList();
  }

  /// Every file in the repository, in one request.
  Future<List<_TreeEntry>> _tree(GitHubRepoRef repo) async {
    final uri = _apiBase.resolve(
      'repos/${repo.owner}/${repo.repo}/git/trees/'
      '${Uri.encodeComponent(repo.resolvedRef)}?recursive=1',
    );
    final response = await _get(uri, accept: 'application/vnd.github+json');

    if (response.statusCode == 404) {
      throw PluginRepositoryException(
        'There is no public repository at ${repo.slug}'
        '${repo.ref == null ? '' : ' on ${repo.ref}'}.',
      );
    }
    if (response.statusCode == 403 || response.statusCode == 429) {
      throw const PluginRepositoryException(
        'GitHub is rate-limiting this device. Try again in a few minutes, or '
        'import the .swayveplugin file instead.',
      );
    }
    if (response.statusCode != 200) {
      throw PluginRepositoryException(
        'GitHub answered ${response.statusCode} for that repository.',
      );
    }

    final decoded = _decodeJson(response.bodyBytes);
    final tree = decoded is Map<String, Object?> ? decoded['tree'] : null;
    if (tree is! List) {
      throw const PluginRepositoryException(
        'GitHub described that repository in a way this build could not read.',
      );
    }
    return [
      for (final entry in tree)
        if (entry is Map<String, Object?> &&
            entry['path'] is String &&
            entry['type'] is String)
          _TreeEntry(entry['path']! as String, entry['type']! as String),
    ];
  }

  /// The `.swayveplugin` assets on the repository's latest release, or none.
  ///
  /// A repository with no releases is not an error — most have none, and this
  /// is the second place looked rather than the first.
  Future<List<({String name, Uri url})>> _releaseAssets(
    GitHubRepoRef repo,
  ) async {
    final http.Response response;
    try {
      response = await _get(
        _apiBase.resolve(
          'repos/${repo.owner}/${repo.repo}/releases/latest',
        ),
        accept: 'application/vnd.github+json',
      );
    } on PluginRepositoryException {
      rethrow;
    } catch (_) {
      return const [];
    }
    if (response.statusCode != 200) return const [];

    final decoded = _decodeJson(response.bodyBytes);
    final assets = decoded is Map<String, Object?> ? decoded['assets'] : null;
    if (assets is! List) return const [];

    final result = <({String name, Uri url})>[];
    for (final asset in assets) {
      if (asset is! Map<String, Object?>) continue;
      final name = asset['name'];
      final url = asset['browser_download_url'];
      if (name is! String || !name.endsWith(_bundleExtension)) continue;
      if (url is! String) continue;
      final parsed = Uri.tryParse(url);
      if (parsed == null) continue;
      result.add((name: name, url: parsed));
      if (result.length >= _maxBundles) break;
    }
    return result;
  }

  /// One file's bytes, or null when it could not be had.
  ///
  /// Null rather than an exception: a single unreadable candidate among
  /// several is a file to skip, and a repository whose every candidate fails
  /// already produces the "nothing found" message that says so.
  Future<Uint8List?> _fetchBytes(Uri uri) async {
    try {
      final response = await _get(uri, accept: '*/*');
      if (response.statusCode != 200) return null;
      if (response.bodyBytes.length > _maxDownloadBytes) return null;
      return response.bodyBytes;
    } catch (_) {
      return null;
    }
  }

  Future<http.Response> _get(Uri uri, {required String accept}) async {
    try {
      return await _http
          .get(uri, headers: {'accept': accept, 'user-agent': _userAgent})
          .timeout(_timeout);
    } on TimeoutException {
      throw const PluginRepositoryException(
        'GitHub did not answer in time. If this keeps happening, your '
        'network may not be able to reach it — import the .swayveplugin '
        'file instead.',
      );
    } catch (error) {
      throw const PluginRepositoryException(
        'Could not reach GitHub. Check the connection, or import the '
        '.swayveplugin file instead.',
      );
    }
  }

  Uri _rawUri(GitHubRepoRef repo, String path) => _rawBase.resolve(
        '${repo.owner}/${repo.repo}/${repo.resolvedRef}/$path',
      );

  void dispose() {
    if (_ownsClient) _http.close();
  }
}

// ------------------------------------------------------------------ helpers

const String _manifestFile = 'plugin.json';
const String _bundleExtension = '.swayveplugin';

class _TreeEntry {
  const _TreeEntry(this.path, this.type);

  final String path;
  final String type;
}

/// Whether [path] is inside the subdirectory a link named, if it named one.
bool _inScope(String path, String? scope) {
  if (scope == null) return true;
  return path == scope || path.startsWith('$scope/');
}

int _depth(String path) => path.split('/').length;

String _basename(String path) => path.split('/').last;

String? _dirname(String path) {
  final index = path.lastIndexOf('/');
  return index <= 0 ? null : path.substring(0, index);
}

Object? _decodeJson(Uint8List bytes) {
  try {
    return jsonDecode(utf8.decode(bytes));
  } catch (_) {
    return null;
  }
}

Map<String, Object?>? _decodeManifest(Uint8List bytes) {
  final decoded = _decodeJson(bytes);
  return decoded is Map<String, Object?> ? decoded : null;
}
