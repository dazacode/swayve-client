/// What this build calls itself.
library;

import 'package:flutter/foundation.dart' show kProfileMode, kReleaseMode;

/// The human-facing version, shown in Settings and compared against releases.
///
/// CI injects the real value from the git tag
/// (`--dart-define=MUSICSYNC_VERSION=1.2.0`); the fallback is what a local
/// `flutter run` reports and should track `pubspec.yaml`. `build_identity_test`
/// pins the two together so they cannot drift.
///
/// This is display and update-check only. Whether two devices can actually
/// talk is decided by `kProtocolVersion`, never by this string — a release
/// that changes nothing on the wire must not lock anyone out.
///
/// Beta builds count *forward* from the shipped 1.1.0 rather than back to
/// 0.x: `UpdateChecker` compares versions numerically, and a beta numbered
/// below the last public release would have every tester told, correctly and
/// uselessly, that an update was available.
const String kAppVersion = String.fromEnvironment(
  'MUSICSYNC_VERSION',
  defaultValue: '1.2.0-beta.5',
);

/// Which binary this is, within a version.
///
/// The version string answers "what is this release"; this answers "which
/// build of it am I holding", and during a beta that is the more useful
/// question by a distance — three testers on `1.2.0-beta.1` may be on three
/// different builds, and only this tells them apart. It increments every time
/// a binary is produced, never resets, and matches `+N` in `pubspec.yaml`,
/// which is what the App Store and Play both read as the build number.
const int kBuildNumber = int.fromEnvironment(
  'MUSICSYNC_BUILD',
  defaultValue: 10,
);

/// Which audience this build was made for: `beta`, or `stable`.
///
/// A separate axis from the version on purpose. A build can carry a stable
/// version string and still be a hand-made one-off going to two people, and
/// the thing a bug report needs to know first is which of those it came from.
const String kReleaseChannel = String.fromEnvironment(
  'MUSICSYNC_CHANNEL',
  defaultValue: 'beta',
);

/// Whether this is a compiled release build rather than a debug or profile one.
///
/// Worth reporting because it changes what a symptom means: an assertion that
/// fires in debug is silent in release, timings are several times apart, and a
/// "slow scan" report from a debug build is not a performance bug.
bool get kIsReleaseBuild => kReleaseMode;

/// One line naming this exact binary, e.g. `1.2.0-beta.1 (3) · beta · release`.
///
/// Written for the top of a diagnostic export and the bottom of a settings
/// screen, where it is the first thing anybody reading a bug report needs and
/// the last thing they should have to assemble themselves.
String get kBuildLabel =>
    '$kAppVersion ($kBuildNumber) · $kReleaseChannel · $_modeLabel';

String get _modeLabel {
  if (kReleaseMode) return 'release';
  if (kProfileMode) return 'profile';
  return 'debug';
}

/// The GitHub repository releases are published to.
const String kReleaseRepo = 'dazacode/swayve-client';

/// Where a person is sent to get a newer build.
Uri releasesPage() =>
    Uri.parse('https://github.com/$kReleaseRepo/releases/latest');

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
