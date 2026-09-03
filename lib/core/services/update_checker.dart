import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_info.dart';

/// One file attached to a release: an APK, an IPA, a zip, an AppImage.
///
/// Named rather than typed, and that is a deliberate limit on how much this
/// layer claims to know. What a file *is* to a given device is a question for
/// `UpdateArtifact`, which reads the name against the platform it is running
/// on; here it is a name, an address and a length, exactly as GitHub gave
/// them.
class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.url,
    required this.size,
  });

  /// The file name as published, e.g. `Swayve-v1.2.0-beta.5.2-arm64-v8a.apk`.
  final String name;

  /// GitHub's `browser_download_url` — unauthenticated, and the same address a
  /// browser would follow from the releases page.
  final Uri url;

  /// Bytes, as GitHub records them. Used to show progress honestly and to
  /// refuse a download that arrived the wrong length.
  final int size;
}

/// A published build, as GitHub describes it.
class ReleaseInfo {
  const ReleaseInfo({
    required this.version,
    required this.name,
    required this.page,
    this.notes = '',
    this.publishedAt,
    this.assets = const [],
  });

  /// Tag as published, e.g. `v1.2.0`.
  final String version;
  final String name;
  final Uri page;
  final String notes;
  final DateTime? publishedAt;

  /// Every file attached to the release. Empty when GitHub listed none, which
  /// is a real state — a release can be published before its builds finish
  /// uploading — and one the updater has to survive rather than assume away.
  final List<ReleaseAsset> assets;

  /// True when this release is newer than the running build.
  ///
  /// [isNewerRelease], not [isNewerVersion]: betas have to be able to offer
  /// the next beta, and a finished release has to be offered to the people who
  /// tested it. See that function for why the coarser comparison is still the
  /// right one everywhere else.
  bool get isNewerThanThisBuild => isNewerRelease(version, kAppVersion);
}

/// How an update check turned out.
///
/// Kept distinct because they call for different sentences: "you're up to
/// date" and "I couldn't find out" are not the same thing, and telling someone
/// the network failed when the truth is that nothing has been published yet
/// sends them looking for a problem that isn't there.
enum UpdateOutcome {
  /// A newer release exists.
  updateAvailable,

  /// The newest release is this one, or older.
  upToDate,

  /// GitHub answered, but the repository has no published releases.
  noReleases,

  /// Offline, rate-limited, or GitHub was unreachable.
  unreachable,
}

typedef UpdateCheckResult = ({UpdateOutcome outcome, ReleaseInfo? release});

/// Asks GitHub whether a newer build has been published.
///
/// This is the one thing in the app that talks to the internet, and it is off
/// unless someone turns it on. The product's promise is that a music library
/// never leaves the local network; a release check carries no library data,
/// but it is still a request to a third party from a device that otherwise
/// makes none, so it is the user's call rather than a default.
///
/// It sends no identifiers — no device id, no library contents, no token.
/// GitHub sees an unauthenticated GET for a public repository's latest
/// release, the same request a browser would make.
class UpdateChecker {
  const UpdateChecker({this.repo = kReleaseRepo, this.endpoint});

  final String repo;

  /// Overrides the URL, so tests can point at a local stub instead of GitHub.
  final Uri? endpoint;

  static const _timeout = Duration(seconds: 8);

  Uri get _url =>
      endpoint ?? Uri.https('api.github.com', '/repos/$repo/releases/latest');

  Future<UpdateCheckResult> check() async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.getUrl(_url).timeout(_timeout);
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json')
        ..set(HttpHeaders.userAgentHeader, 'Swayve/$kAppVersion');

      final response = await request.close().timeout(_timeout);

      // GitHub answers 404 for a repository that simply has no releases yet.
      // That is a real answer, not a failure.
      if (response.statusCode == 404) {
        await response.drain<void>();
        return (outcome: UpdateOutcome.noReleases, release: null);
      }
      if (response.statusCode != 200) {
        await response.drain<void>();
        return (outcome: UpdateOutcome.unreachable, release: null);
      }

      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(_timeout);
      final json = jsonDecode(body);
      if (json is! Map<String, Object?>) {
        return (outcome: UpdateOutcome.unreachable, release: null);
      }

      final tag = (json['tag_name'] as String?)?.trim();
      if (tag == null || tag.isEmpty) {
        return (outcome: UpdateOutcome.noReleases, release: null);
      }

      final name = (json['name'] as String?)?.trim();
      final release = ReleaseInfo(
        version: tag,
        name: name == null || name.isEmpty ? tag : name,
        page:
            Uri.tryParse((json['html_url'] as String?) ?? '') ?? releasesPage(),
        notes: (json['body'] as String?) ?? '',
        publishedAt: DateTime.tryParse((json['published_at'] as String?) ?? ''),
        assets: _assetsIn(json['assets']),
      );

      return (
        outcome: release.isNewerThanThisBuild
            ? UpdateOutcome.updateAvailable
            : UpdateOutcome.upToDate,
        release: release,
      );
    } catch (_) {
      // Offline, DNS failure, timeout, malformed JSON — all the same outcome:
      // we don't know, and the app carries on regardless.
      return (outcome: UpdateOutcome.unreachable, release: null);
    } finally {
      client.close(force: true);
    }
  }
}

/// Reads the `assets` array, skipping anything malformed rather than failing.
///
/// One unreadable entry must not cost the whole check: a release whose asset
/// list GitHub has half-populated is a normal thing to catch mid-publish, and
/// the honest answer is the files that *are* there.
List<ReleaseAsset> _assetsIn(Object? raw) {
  if (raw is! List) return const [];
  return [
    for (final entry in raw)
      if (entry is Map<String, Object?>) ?_assetFrom(entry),
  ];
}

ReleaseAsset? _assetFrom(Map<String, Object?> json) {
  final name = (json['name'] as String?)?.trim();
  final url = Uri.tryParse((json['browser_download_url'] as String?) ?? '');
  if (name == null || name.isEmpty || url == null || !url.hasAuthority) {
    return null;
  }
  return ReleaseAsset(
    name: name,
    url: url,
    size: switch (json['size']) {
      final int size => size,
      final num size => size.toInt(),
      _ => 0,
    },
  );
}
