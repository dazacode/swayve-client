import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/app/theme/platform.dart';

/// The rule that decides which Apple material a device gets.
///
/// Expressed as a pure function here so it can be tested at every version
/// boundary — `AppPlatform.material` reads the real OS and can only ever
/// report one answer on the machine running the suite.
AppleMaterial materialFor(int? majorVersion) {
  if (majorVersion == null) return AppleMaterial.frostedBlur;
  return majorVersion >= AppPlatform.liquidGlassFrom
      ? AppleMaterial.liquidGlass
      : AppleMaterial.frostedBlur;
}

/// The same rule for Windows, kept pure for the same reason.
WindowsRelease releaseFor(int? build) {
  if (build == null) return WindowsRelease.windows10;
  if (build >= AppPlatform.windows11ModernBuild) {
    return WindowsRelease.windows11Modern;
  }
  if (build >= AppPlatform.windows11Build) return WindowsRelease.windows11;
  return WindowsRelease.windows10;
}

/// Which set of interface conventions a platform gets, kept pure for the same
/// reason as the two rules above.
UiConventions conventionsFor({required bool isApple, required bool isWindows}) {
  if (isApple) return UiConventions.cupertino;
  if (isWindows) return UiConventions.fluent;
  return UiConventions.material;
}

void main() {
  group('choosing interface conventions by platform', () {
    test('Windows follows WinUI', () {
      expect(
        conventionsFor(isApple: false, isWindows: true),
        UiConventions.fluent,
      );
    });

    test(
      'Apple platforms follow Cupertino, even on a Windows-shaped guess',
      () {
        expect(
          conventionsFor(isApple: true, isWindows: false),
          UiConventions.cupertino,
        );
        expect(
          conventionsFor(isApple: true, isWindows: true),
          UiConventions.cupertino,
          reason: 'Apple wins; the two are never both true in practice',
        );
      },
    );

    test('anything else falls back to Material', () {
      expect(
        conventionsFor(isApple: false, isWindows: false),
        UiConventions.material,
      );
    });

    test('the running machine agrees with the rule', () {
      // Ties the pure rule to the real implementation on whichever platform is
      // running the suite — Windows here, Linux or macOS in CI.
      expect(
        AppPlatform.conventions,
        conventionsFor(
          isApple: Platform.isIOS || Platform.isMacOS,
          isWindows: Platform.isWindows,
        ),
      );
    });

    test('Windows conventions never claim to be Apple ones', () {
      expect(AppPlatform.isFluent && AppPlatform.isCupertino, isFalse);
    });
  });

  group('choosing an Apple material by OS version', () {
    test('iOS 26 is the first release that gets Liquid Glass', () {
      expect(materialFor(26), AppleMaterial.liquidGlass);
      expect(materialFor(25), AppleMaterial.frostedBlur);
      expect(AppPlatform.liquidGlassFrom, 26);
    });

    test('later releases keep it', () {
      expect(materialFor(27), AppleMaterial.liquidGlass);
      expect(materialFor(30), AppleMaterial.liquidGlass);
    });

    test('every earlier release keeps the flat blur', () {
      for (final version in [15, 16, 17, 18]) {
        expect(
          materialFor(version),
          AppleMaterial.frostedBlur,
          reason: 'iOS $version predates Liquid Glass',
        );
      }
    });

    test('an unknown version falls back to the flat blur', () {
      // Glass on an old OS is actively wrong; flat blur on a new one is merely
      // dated. When we cannot tell, take the survivable mistake.
      expect(materialFor(null), AppleMaterial.frostedBlur);
    });
  });

  group('choosing a Windows generation by build number', () {
    test('build 22000 is the Windows 11 boundary', () {
      // Windows 11 still reports itself as 10.0, so the build number is the
      // only thing that separates it from Windows 10.
      expect(releaseFor(21996), WindowsRelease.windows10);
      expect(releaseFor(22000), WindowsRelease.windows11);
    });

    test('22H2 is where Mica became documented API', () {
      expect(releaseFor(22620), WindowsRelease.windows11);
      expect(releaseFor(22621), WindowsRelease.windows11Modern);
      expect(releaseFor(26200), WindowsRelease.windows11Modern);
    });

    test('Windows 10 builds map to Windows 10', () {
      for (final build in [10240, 17763, 19041, 19045]) {
        expect(releaseFor(build), WindowsRelease.windows10);
      }
    });

    test('only Windows 11 is in the Fluent-materials era', () {
      expect(WindowsRelease.windows10.isFluentEra, isFalse);
      expect(WindowsRelease.windows11.isFluentEra, isTrue);
      expect(WindowsRelease.windows11Modern.isFluentEra, isTrue);
    });

    test('an unreadable build falls back to Windows 10', () {
      // Square and solid looks plain on Windows 11; asking a Windows 10 for
      // materials it does not have looks broken.
      expect(releaseFor(null), WindowsRelease.windows10);
    });
  });

  group('AppPlatform on the machine running these tests', () {
    test('reports a coherent material for its own conventions', () {
      // Windows and Linux must never be handed an Apple material.
      if (!AppPlatform.isCupertino) {
        expect(AppPlatform.material, AppleMaterial.frostedBlur);
        expect(AppPlatform.usesLiquidGlass, isFalse);
      }
    });

    test('version parsing yields a plausible number or nothing at all', () {
      final version = AppPlatform.majorVersion;
      if (version != null) {
        // Parsed from an OS string, so guard against it picking up a build
        // number or a stray zero.
        expect(version, greaterThan(0));
        expect(version, lessThan(1000));
      }
    });

    test('a Mac still asks to look like an Apple platform', () {
      // The whole reason `isMacDevice` is one narrow getter rather than a
      // fourth `UiConventions` value. Every site that asks `isCupertino` is
      // written as "Apple, or else Material", so a Mac that stopped answering
      // yes would fall down the Material branch and end up looking *less* like
      // a Mac. It has to keep saying yes.
      if (Platform.isMacOS) {
        expect(AppPlatform.isCupertino, isTrue);
        expect(AppPlatform.conventions, UiConventions.cupertino);
      }
    });

    test('nothing is read on a platform the number means nothing on', () {
      // This is the bug that turned a release red. `operatingSystemVersion` is
      // free-form, and a Windows CI runner answers
      // '"Windows Server 2022 Datacenter" 10.0 (Build 20348)' — where the
      // first number is the product year, not a version. Reading it there was
      // never useful: the value drives one Apple-only decision, and Windows
      // has its own build number for its own generation.
      if (!Platform.isIOS && !Platform.isMacOS) {
        expect(
          AppPlatform.majorVersion,
          isNull,
          reason: 'only Apple platforms report a version this app can read',
        );
      }
    });
  });

  group('is this really a Mac', () {
    test('it agrees with the operating system', () {
      // The narrow question, and the only one this getter answers. It is not
      // "should this look like Apple" — `isCupertino` is that, and it is true
      // on an iPhone and true under `MUSICSYNC_UI=cupertino` on a Windows
      // desk. This one is hardware.
      expect(AppPlatform.isMacDevice, !kIsWeb && Platform.isMacOS);
    });

    test('a Mac is an Apple device, and an iPhone is not a Mac', () {
      // The two live side by side and one contains the other. Getting them the
      // wrong way round would put the Mac-only behaviours — a window-attached
      // sheet, a pointer-sized target — onto an iPhone, where they are the
      // thing being avoided.
      if (AppPlatform.isMacDevice) expect(AppPlatform.isAppleDevice, isTrue);
      if (!kIsWeb && Platform.isIOS) expect(AppPlatform.isMacDevice, isFalse);
    });

    test('it never agrees with the Windows escape hatch', () {
      // The two hardware questions, and no machine answers yes to both.
      expect(AppPlatform.isMacDevice && AppPlatform.isWindowsDevice, isFalse);
    });

    test('every other desktop says no', () {
      if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
        expect(
          AppPlatform.isMacDevice,
          isFalse,
          reason: 'the Windows and Linux builds must not change at all',
        );
      }
    });
  });
}
