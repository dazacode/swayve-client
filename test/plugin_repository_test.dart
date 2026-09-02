import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:music_sync/core/plugins/plugin_repository.dart';

import 'support/plugin_bundle_builder.dart';

/// A repository answered entirely out of a map of path → body.
///
/// Keyed by `<host><path>` so a test can say what the tree request answers and
/// what each file answers without matching on query strings, and so an
/// unexpected request is a 404 rather than a hang.
MockClient _github({
  required Map<String, Object?> tree,
  Map<String, List<int>> files = const {},
  Map<String, Object?>? latestRelease,
  Map<String, List<int>> assets = const {},
  int treeStatus = 200,
}) {
  return MockClient((request) async {
    final uri = request.url;
    if (uri.host == 'api.github.com' && uri.path.contains('/git/trees/')) {
      return http.Response(
        jsonEncode(tree),
        treeStatus,
        headers: {'content-type': 'application/json'},
      );
    }
    if (uri.host == 'api.github.com' && uri.path.endsWith('/releases/latest')) {
      if (latestRelease == null) return http.Response('{}', 404);
      return http.Response(
        jsonEncode(latestRelease),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (uri.host == 'raw.githubusercontent.com') {
      final body = files[uri.path];
      if (body == null) return http.Response('not found', 404);
      return http.Response.bytes(body, 200);
    }
    final asset = assets[uri.path];
    if (asset != null) return http.Response.bytes(asset, 200);
    return http.Response('not found', 404);
  });
}

Map<String, Object?> _tree(List<String> paths) => {
  'tree': [
    for (final path in paths) {'path': path, 'type': 'blob'},
  ],
};

List<int> _json(Map<String, Object?> value) => utf8.encode(jsonEncode(value));

void main() {
  group('reading a repository address', () {
    test('takes the browser address, the clone url and the bare name', () {
      for (final input in [
        'https://github.com/dazacode/Daza-Swayve-plugins',
        'https://github.com/dazacode/Daza-Swayve-plugins/',
        'http://www.github.com/dazacode/Daza-Swayve-plugins.git',
        'github.com/dazacode/Daza-Swayve-plugins',
        'git@github.com:dazacode/Daza-Swayve-plugins.git',
        '  dazacode/Daza-Swayve-plugins  ',
      ]) {
        final parsed = GitHubRepoRef.parse(input);
        expect(parsed, isNotNull, reason: input);
        expect(parsed!.slug, 'dazacode/Daza-Swayve-plugins', reason: input);
        expect(parsed.ref, isNull, reason: input);
        expect(parsed.path, isNull, reason: input);
      }
    });

    test('keeps the branch and directory a deep link names', () {
      final parsed = GitHubRepoRef.parse(
        'https://github.com/dazacode/Daza-Swayve-plugins/tree/main/youtube_music',
      )!;
      expect(parsed.ref, 'main');
      expect(parsed.path, 'youtube_music');
      expect(parsed.resolvedRef, 'main');
    });

    test('a link to the manifest itself means the directory holding it', () {
      final parsed = GitHubRepoRef.parse(
        'https://github.com/o/r/blob/main/soundcloud/plugin.json',
      )!;
      expect(parsed.path, 'soundcloud');
    });

    test('another host is not quietly read as a GitHub path', () {
      expect(GitHubRepoRef.parse('https://gitlab.com/owner/repo'), isNull);
      expect(GitHubRepoRef.parse('https://example.com/owner/repo'), isNull);
      expect(GitHubRepoRef.parse('owner'), isNull);
      expect(GitHubRepoRef.parse(''), isNull);
    });
  });

  group('discovering plugins', () {
    test(
      'finds a plugin.json in a subdirectory, and names the directory',
      () async {
        final source = PluginRepositorySource(
          httpClient: _github(
            tree: _tree([
              'README.md',
              'youtube_music/plugin.json',
              'youtube_music/lib/src/parsing/item_parser.dart',
            ]),
            files: {
              '/dazacode/Daza-Swayve-plugins/HEAD/youtube_music/plugin.json':
                  _json(
                    testManifest(
                      id: 'app.swayve.plugins.youtube_music',
                      name: 'YouTube Music',
                      permissions: ['network', 'webview'],
                    ),
                  ),
            },
          ),
        );

        final found = await source.discover(
          'https://github.com/dazacode/Daza-Swayve-plugins',
        );

        expect(found, hasLength(1));
        expect(found.single.manifest.name, 'YouTube Music');
        expect(found.single.manifest.permissions, ['network', 'webview']);
        expect(found.single.location, 'youtube_music');
        expect(found.single.packaged, isFalse);
      },
    );

    test('a repository with two plugins offers both', () async {
      final source = PluginRepositorySource(
        httpClient: _github(
          tree: _tree(['youtube_music/plugin.json', 'soundcloud/plugin.json']),
          files: {
            '/o/r/HEAD/youtube_music/plugin.json': _json(
              testManifest(id: 'a.ytm', name: 'YouTube Music'),
            ),
            '/o/r/HEAD/soundcloud/plugin.json': _json(
              testManifest(id: 'a.sc', name: 'SoundCloud'),
            ),
          },
        ),
      );

      final found = await source.discover('o/r');
      expect(
        found.map((plugin) => plugin.manifest.name),
        containsAll(['YouTube Music', 'SoundCloud']),
      );
    });

    test('a directory in the link narrows it to that plugin', () async {
      final source = PluginRepositorySource(
        httpClient: _github(
          tree: _tree(['youtube_music/plugin.json', 'soundcloud/plugin.json']),
          files: {
            '/o/r/main/youtube_music/plugin.json': _json(
              testManifest(id: 'a.ytm', name: 'YouTube Music'),
            ),
            '/o/r/main/soundcloud/plugin.json': _json(
              testManifest(id: 'a.sc', name: 'SoundCloud'),
            ),
          },
        ),
      );

      final found = await source.discover(
        'https://github.com/o/r/tree/main/soundcloud',
      );
      expect(found, hasLength(1));
      expect(found.single.manifest.name, 'SoundCloud');
    });

    test(
      'a packaged bundle wins over the manifest it was built from',
      () async {
        final manifest = testManifest(id: 'a.ytm', name: 'YouTube Music');
        final source = PluginRepositorySource(
          httpClient: _github(
            tree: _tree([
              'youtube_music/plugin.json',
              'dist/youtube_music-0.1.0.swayveplugin',
            ]),
            files: {
              '/o/r/HEAD/youtube_music/plugin.json': _json(manifest),
              '/o/r/HEAD/dist/youtube_music-0.1.0.swayveplugin':
                  buildTestPluginBundle(manifest: manifest, signed: true),
            },
          ),
        );

        final found = await source.discover('o/r');
        expect(found, hasLength(1));
        expect(found.single.packaged, isTrue);
        expect(found.single.signed, isTrue);
        expect(found.single.location, 'dist/youtube_music-0.1.0.swayveplugin');
      },
    );

    test('falls back to a release asset when the tree holds nothing', () async {
      final bundle = buildTestPluginBundle(
        manifest: testManifest(id: 'a.ytm', name: 'YouTube Music'),
      );
      final source = PluginRepositorySource(
        httpClient: _github(
          tree: _tree(['README.md', 'lib/main.dart']),
          latestRelease: {
            'assets': [
              {
                'name': 'youtube_music-0.1.0.swayveplugin',
                'browser_download_url':
                    'https://github.com/o/r/releases/download/v0.1.0/'
                    'youtube_music-0.1.0.swayveplugin',
              },
            ],
          },
          assets: {
            '/o/r/releases/download/v0.1.0/youtube_music-0.1.0.swayveplugin':
                bundle,
          },
        ),
      );

      final found = await source.discover('o/r');
      expect(found, hasLength(1));
      expect(found.single.location, 'youtube_music-0.1.0.swayveplugin');
      expect(found.single.packaged, isTrue);
    });

    test('a repository with no plugin says so, by name', () async {
      final source = PluginRepositorySource(
        httpClient: _github(tree: _tree(['README.md'])),
      );

      expect(
        source.discover('o/r'),
        throwsA(
          isA<PluginRepositoryException>().having(
            (error) => error.message,
            'message',
            contains('No Swayve plugin in o/r'),
          ),
        ),
      );
    });

    test('a manifest this build cannot use reports its own reason', () async {
      final source = PluginRepositorySource(
        httpClient: _github(
          tree: _tree(['plugin.json']),
          files: {
            '/o/r/HEAD/plugin.json': _json({
              ...testManifest(name: 'Future Plugin'),
              'swayvePluginApi': 99,
            }),
          },
        ),
      );

      expect(
        source.discover('o/r'),
        throwsA(
          isA<PluginRepositoryException>().having(
            (error) => error.message,
            'message',
            contains('Future Plugin requires a newer version of Swayve'),
          ),
        ),
      );
    });

    test(
      'a repository nobody can read is not reported as an empty one',
      () async {
        final source = PluginRepositorySource(
          httpClient: _github(tree: const {}, treeStatus: 404),
        );

        expect(
          source.discover('o/private'),
          throwsA(
            isA<PluginRepositoryException>().having(
              (error) => error.message,
              'message',
              contains('no public repository at o/private'),
            ),
          ),
        );
      },
    );

    test(
      'an address that is not a repository never leaves the device',
      () async {
        var requests = 0;
        final source = PluginRepositorySource(
          httpClient: MockClient((request) async {
            requests++;
            return http.Response('{}', 200);
          }),
        );

        await expectLater(
          source.discover('https://gitlab.com/owner/repo'),
          throwsA(isA<PluginRepositoryException>()),
        );
        expect(requests, 0);
      },
    );
  });
}
