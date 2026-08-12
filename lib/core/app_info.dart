/// What this build calls itself.
library;

/// The human-facing version, shown in Settings and compared against releases.
///
/// CI injects the real value from the git tag
/// (`--dart-define=MUSICSYNC_VERSION=1.2.0`); the fallback is what a local
/// `flutter run` reports and should track `pubspec.yaml`.
///
/// This is display and update-check only. Whether two devices can actually
/// talk is decided by `kProtocolVersion`, never by this string — a release
/// that changes nothing on the wire must not lock anyone out.
const String kAppVersion = String.fromEnvironment(
  'MUSICSYNC_VERSION',
  defaultValue: '1.1.0',
);

/// The GitHub repository releases are published to.
const String kReleaseRepo = 'dazacode/personalmusicsyncproject';

/// Where a person is sent to get a newer build.
Uri releasesPage() => Uri.parse('https://github.com/$kReleaseRepo/releases/latest');

/// Compares two dotted version strings.
///
/// Returns &lt;0 when [a] is older than [b], 0 when they match, &gt;0 when newer.
/// Missing components count as zero, so `1.2` and `1.2.0` are the same
/// version. Anything non-numeric — a `-beta` suffix, a stray `v` — is stripped
/// rather than throwing, because this runs against whatever text a release tag
/// happens to carry and must never take the app down over a typo.
int compareVersions(String a, String b) {
  final left = _parts(a);
  final right = _parts(b);
  final length = left.length > right.length ? left.length : right.length;

  for (var i = 0; i < length; i++) {
    final l = i < left.length ? left[i] : 0;
    final r = i < right.length ? right[i] : 0;
    if (l != r) return l < r ? -1 : 1;
  }
  return 0;
}

/// True when [candidate] is a strictly newer version than [current].
bool isNewerVersion(String candidate, String current) =>
    compareVersions(candidate, current) > 0;

List<int> _parts(String version) {
  // Drop a leading "v", then anything from the first pre-release marker on:
  // "v1.4.0-beta.2+7" is compared as 1.4.0.
  var cleaned = version.trim();
  if (cleaned.startsWith('v') || cleaned.startsWith('V')) {
    cleaned = cleaned.substring(1);
  }
  final cut = cleaned.indexOf(RegExp(r'[-+ ]'));
  if (cut >= 0) cleaned = cleaned.substring(0, cut);

  return [
    for (final part in cleaned.split('.'))
      int.tryParse(part.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0,
  ];
}
