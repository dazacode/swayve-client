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

void main() {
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
  });
}
