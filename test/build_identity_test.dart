import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/app_info.dart';

/// Pinning what the app says it is to what it was built as.
///
/// A build number that disagrees with `pubspec.yaml` is not a cosmetic bug
/// during a beta. It is the bug that makes every other bug report unusable:
/// three testers on three builds all reporting "1.2.0-beta.1", and nobody able
/// to say which binary the crash came from. The constants and the pubspec are
/// edited by hand, on different days, for different reasons — so the only
/// thing that can keep them together is a test that reads the file.
///
/// The version is read from disk rather than duplicated here on purpose. A
/// literal in this file would be a third place to remember, which is the
/// problem rather than the fix.
void main() {
  late String pubspecVersion;

  setUpAll(() {
    // `flutter test` runs from the package root, which is what makes this
    // relative path safe — and the read is deliberately unguarded, because a
    // missing pubspec should fail loudly rather than skip the check.
    final lines = File('pubspec.yaml').readAsLinesSync();
    final line = lines.firstWhere(
      (line) => line.startsWith('version:'),
      orElse: () => '',
    );
    pubspecVersion = line.substring('version:'.length).trim();
  });

  test('pubspec carries a name and a build number', () {
    expect(
      pubspecVersion,
      matches(RegExp(r'^\d+\.\d+\.\d+(-[A-Za-z0-9.]+)?\+\d+$')),
      reason: 'The version line is what the stores read as build metadata.',
    );
  });

  test('kAppVersion is the name half of the pubspec version', () {
    expect(pubspecVersion.split('+').first, kAppVersion);
  });

  test('kBuildNumber is the build half of the pubspec version', () {
    expect(int.parse(pubspecVersion.split('+').last), kBuildNumber);
  });

  test('this is a beta, and says so', () {
    expect(kAppVersion, contains('-beta.'));
    expect(kReleaseChannel, 'beta');
  });

  test('the build label names the binary in one line', () {
    expect(kBuildLabel, startsWith('$kAppVersion ($kBuildNumber) · '));
    expect(kBuildLabel, contains(kReleaseChannel));
    expect(
      kBuildLabel,
      kIsReleaseBuild
          ? contains('release')
          : anyOf(contains('debug'), contains('profile')),
    );
  });

  test('a test run is not a release build', () {
    expect(
      kIsReleaseBuild,
      isFalse,
      reason: 'kReleaseMode is what this reads, and tests are never it.',
    );
  });

  group('the beta suffix does not break version comparison', () {
    test('the pre-release marker is stripped, not parsed', () {
      expect(compareVersions('1.2.0-beta.1', '1.2.0'), 0);
      expect(compareVersions('v1.2.0-beta.1+3', '1.2.0'), 0);
    });

    test('the beta is newer than the release it went forward from', () {
      expect(
        isNewerVersion(kAppVersion, '1.1.0'),
        isTrue,
        reason:
            'Counting forward from 1.1.0 is what stops UpdateChecker '
            'telling every tester that the last public release is an update.',
      );
    });

    test('a released tag matching this build is not an update', () {
      expect(
        isNewerVersion('v$kAppVersion', kAppVersion),
        isFalse,
        reason:
            'This is exactly what update_checker_test asserts, from the '
            'other side.',
      );
      expect(isNewerVersion('v1.1.0', kAppVersion), isFalse);
      expect(isNewerVersion('v1.3.0', kAppVersion), isTrue);
    });
  });
}
