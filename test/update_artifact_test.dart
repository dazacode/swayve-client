import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/services/update_checker.dart';
import 'package:music_sync/core/services/updates/update_artifact.dart';

/// Picking the one file out of a release that this device can actually use.
///
/// Worth testing on its own because every wrong answer here is expensive and
/// none of them look like a bug: an arm64 phone handed the armeabi-v7a APK
/// installs a slower build and nothing complains, an x86_64 one downloads
/// forty megabytes to fail at the install dialog, and a `.deb` install offered
/// an AppImage quietly replaces nothing at all.
ReleaseAsset _asset(String name, {int size = 1000}) => ReleaseAsset(
  name: name,
  url: Uri.parse('https://example.invalid/$name'),
  size: size,
);

ReleaseInfo _release(List<String> names) => ReleaseInfo(
  version: 'v1.2.0-beta.6',
  name: 'Swayve v1.2.0-beta.6',
  page: Uri.parse('https://example.invalid/releases/latest'),
  assets: [for (final name in names) _asset(name)],
);

void main() {
  final full = _release([
    'Swayve-v1.2.0-beta.6-arm64-v8a.apk',
    'Swayve-v1.2.0-beta.6-armeabi-v7a.apk',
    'Swayve-v1.2.0-beta.6-x86_64.apk',
    'Swayve-v1.2.0-beta.6-unsigned.ipa',
    'Swayve-v1.2.0-beta.6-windows.zip',
    'Swayve-1.2.0-beta.6-x86_64.AppImage',
    'swayve_1.2.0-beta.6_amd64.deb',
    'swayve-1.2.0-0.beta.6.x86_64.rpm',
  ]);

  test('Windows takes the zip', () {
    final artifact = artifactFor(full, kind: InstallKind.windowsFolder);
    expect(artifact!.name, 'Swayve-v1.2.0-beta.6-windows.zip');
  });

  test('an AppImage install takes the AppImage, not the deb', () {
    final artifact = artifactFor(full, kind: InstallKind.linuxAppImage);
    expect(artifact!.name, endsWith('.AppImage'));
  });

  test('a package-manager install is offered nothing at all', () {
    // Not a gap: updating a .deb needs root, and the honest answer is to send
    // somebody to their package manager rather than download something that
    // cannot be installed.
    expect(artifactFor(full, kind: InstallKind.linuxSystemPackage), isNull);
  });

  test('iOS takes the IPA', () {
    final artifact = artifactFor(full, kind: InstallKind.iosSideload);
    expect(artifact!.name, endsWith('.ipa'));
  });

  group('Android picks by ABI', () {
    test("the phone's first choice wins", () {
      final artifact = artifactFor(
        full,
        kind: InstallKind.androidPackage,
        abis: const ['arm64-v8a', 'armeabi-v7a'],
      );
      expect(artifact!.name, endsWith('-arm64-v8a.apk'));
    });

    test('a 32-bit phone is not handed the 64-bit build', () {
      final artifact = artifactFor(
        full,
        kind: InstallKind.androidPackage,
        abis: const ['armeabi-v7a'],
      );
      expect(artifact!.name, endsWith('-armeabi-v7a.apk'));
    });

    test('order is preference, not coincidence', () {
      // Android hands back SUPPORTED_ABIS best-first. Reversing it here proves
      // the code follows that order rather than the order of the asset list,
      // which is whatever GitHub felt like.
      final artifact = artifactFor(
        full,
        kind: InstallKind.androidPackage,
        abis: const ['x86_64', 'arm64-v8a'],
      );
      expect(artifact!.name, endsWith('-x86_64.apk'));
    });

    test('no ABI list means no guess', () {
      // A guess that is wrong costs a whole download and fails at the install
      // dialog. Sending somebody to the releases page is the better answer.
      expect(
        artifactFor(full, kind: InstallKind.androidPackage),
        isNull,
      );
    });

    test('an architecture this release skipped gets nothing', () {
      expect(
        artifactFor(
          full,
          kind: InstallKind.androidPackage,
          abis: const ['riscv64'],
        ),
        isNull,
      );
    });
  });

  test('a release still uploading its assets offers nothing', () {
    final empty = _release(const []);
    for (final kind in InstallKind.values) {
      expect(artifactFor(empty, kind: kind), isNull, reason: kind.name);
    }
  });

  test('only the three that can finish the job say they can', () {
    expect(InstallKind.windowsFolder.canSelfInstall, isTrue);
    expect(InstallKind.linuxAppImage.canSelfInstall, isTrue);
    expect(InstallKind.androidPackage.canSelfInstall, isTrue);
    // iOS hands off to AltStore, which is not the same claim.
    expect(InstallKind.iosSideload.canSelfInstall, isFalse);
    expect(InstallKind.linuxSystemPackage.canSelfInstall, isFalse);
    expect(InstallKind.unknown.canSelfInstall, isFalse);
  });

  test('the running host is recognised for what it is', () {
    // Linux is the only platform whose answer depends on the environment: an
    // AppImage and a .deb install run byte-identical binaries, and APPIMAGE is
    // the only thing that tells them apart. macOS really is `unknown` — there
    // is no self-install route written for it — and asserting otherwise is how
    // this test failed on the macOS runner that builds the iOS IPA.
    final kind = detectInstallKind();
    if (Platform.isWindows) {
      expect(kind, InstallKind.windowsFolder);
    } else if (Platform.isLinux) {
      expect(
        kind,
        anyOf(InstallKind.linuxAppImage, InstallKind.linuxSystemPackage),
      );
    } else {
      expect(kind, InstallKind.unknown);
    }
  });
}
