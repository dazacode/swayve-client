import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../app_info.dart';

/// A published build, as GitHub describes it.
class ReleaseInfo {
  const ReleaseInfo({
    required this.version,
    required this.name,
    required this.page,
    this.notes = '',
    this.publishedAt,
  });

  /// Tag as published, e.g. `v1.2.0`.
  final String version;
  final String name;
  final Uri page;
  final String notes;
  final DateTime? publishedAt;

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
