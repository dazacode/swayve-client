import 'dart:io';

import 'package:flutter/foundation.dart';

/// Which set of interface conventions this build should follow.
///
/// The design tokens stay the same on every platform — one palette, one type
/// scale — because the app should still look like itself. What changes is
/// *behaviour*: how a page arrives, how you go back, where a menu appears, how
/// a list scrolls past its end. Those are the things that make software feel
/// borrowed from another platform when they're wrong, and no amount of visual
/// polish covers for them.
enum UiConventions {
  /// Apple: back-swipe, action sheets, rubber-band scrolling, large titles.
  cupertino,

  /// Windows: WinUI. A navigation view down the side, toggle switches, content
  /// dialogs, info bars — the controls the rest of the operating system uses.
  fluent,

  /// Everything else.
  material,
}

/// Which Apple surface material to draw.
///
/// iOS 26 replaced the flat translucency of the previous decade with Liquid
/// Glass: the same blur, but saturated, lit along its edges, and shaped with
/// continuous corners. Running one on the other's OS looks wrong in opposite
/// directions — glass on iOS 18 looks gaudy, flat blur on iOS 26 looks like an
/// app that stopped being maintained.
enum AppleMaterial {
  /// iOS 26 and later.
  liquidGlass,

  /// iOS 18 and earlier: plain translucent blur.
  frostedBlur,
}

/// Forces the convention, for looking at the iOS interface without an iPhone.
///
///     flutter run -d windows --dart-define=MUSICSYNC_UI=cupertino
///
/// This exists because the iOS build has never run on a device — see the
/// README. Being able to drive the Apple layout on a desktop is the only way
/// its behaviour gets checked at all before someone sideloads it.
const _override = String.fromEnvironment('MUSICSYNC_UI');

/// Which generation of Windows design language to follow.
///
/// Flutter itself decides the floor here: its own version validator refuses
/// major versions 6, 7 and 8, so **Windows 7 and 8 cannot run this app at
/// all**. Styling for them would be code that can never execute, so the ladder
/// starts at Windows 10.
enum WindowsRelease {
  /// Windows 10. Square window corners, solid surfaces, no system backdrop.
  windows10,

  /// Windows 11 21H2. Rounded corners and Mica, the latter behind the
  /// undocumented attribute that shipped before the supported one existed.
  windows11,

  /// Windows 11 22H2 and later: Mica and Acrylic as documented API.
  windows11Modern;

  /// True for anything that draws rounded windows and layered materials.
  bool get isFluentEra => this != WindowsRelease.windows10;
}

/// Pretends to be a given major iOS version, so both materials can be looked
/// at from one machine:
///
///     --dart-define=MUSICSYNC_UI=cupertino --dart-define=MUSICSYNC_IOS=26
const _versionOverride = int.fromEnvironment('MUSICSYNC_IOS', defaultValue: 0);

/// Pretends to be a given Windows build number, for the same reason.
///
///     --dart-define=MUSICSYNC_WINBUILD=19045   (Windows 10 22H2)
const _windowsBuildOverride = int.fromEnvironment(
  'MUSICSYNC_WINBUILD',
  defaultValue: 0,
);

/// The Windows build number, read once.
///
/// `Platform.operatingSystemVersion` reads
/// `"Windows 11 Home" 10.0 (Build 26200)`. The build number is the only part
/// worth reading: Windows 11 still reports itself as 10.0, so the major
/// version cannot tell the two apart — build 22000 is the boundary.
int? _readWindowsBuild() {
  if (kIsWeb || !Platform.isWindows) return null;
  try {
    final match = RegExp(
      r'Build\s+(\d+)',
    ).firstMatch(Platform.operatingSystemVersion);
    return match == null ? null : int.tryParse(match.group(1)!);
  } catch (_) {
    return null;
  }
}

/// The major OS version, read once.
///
/// `Platform.operatingSystemVersion` on iOS reads
/// `"Version 26.0 (Build 23A344)"`, so the first number in it is the major
/// version. Parsing that avoids a plugin dependency for one integer — and it
/// degrades to null rather than throwing if Apple ever changes the wording,
/// which lands on the older, safer material rather than crashing.
int? _readMajorVersion() {
  if (kIsWeb) return null;

  // Apple platforms only, and not merely as an optimisation. This number
  // exists for one decision — whether the OS is new enough for Liquid Glass —
  // and `operatingSystemVersion` is a free-form string whose first number
  // means something different everywhere. iOS reports "Version 26.0 (Build
  // 23A123)" and the answer is 26; a Windows CI runner reports
  // '"Windows Server 2022 Datacenter" 10.0 (Build 20348)' and the first number
  // is the product year. Windows has [AppPlatform.windowsBuild] for its own
  // generation, so there is nothing here for it to want.
  if (!Platform.isIOS && !Platform.isMacOS) return null;

  try {
    final match = RegExp(r'\d+').firstMatch(Platform.operatingSystemVersion);
    return match == null ? null : int.tryParse(match.group(0)!);
  } catch (_) {
    return null;
  }
}

abstract final class AppPlatform {
  static UiConventions get conventions {
    switch (_override) {
      case 'cupertino':
        return UiConventions.cupertino;
      case 'fluent':
        return UiConventions.fluent;
      case 'material':
        return UiConventions.material;
    }
    if (kIsWeb) return UiConventions.material;
    if (Platform.isIOS || Platform.isMacOS) return UiConventions.cupertino;
    if (Platform.isWindows) return UiConventions.fluent;
    return UiConventions.material;
  }

  /// True when the interface should follow Apple's conventions.
  static bool get isCupertino => conventions == UiConventions.cupertino;

  /// True when the interface should follow Windows' own conventions.
  static bool get isFluent => conventions == UiConventions.fluent;

  /// True when this is really an Apple device, regardless of any override.
  ///
  /// Used for the few things that must not be faked: haptics, and anything
  /// that would call a platform channel that doesn't exist elsewhere.
  static bool get isAppleDevice =>
      !kIsWeb && (Platform.isIOS || Platform.isMacOS);

  /// True when this is really a Mac, regardless of any override.
  ///
  /// The Apple counterpart of [isWindowsDevice], and it exists for the same
  /// kind of reason. [isCupertino] answers "should this look like Apple", and
  /// a Mac answers yes to that and must go on answering yes: the Cupertino
  /// icons, the Cupertino controls and Liquid Glass are all correct on a Mac,
  /// and every one of the sites that asks is written as "Apple, or else
  /// Material" — so a Mac that stopped saying yes would fall down the Material
  /// branch and end up looking less like a Mac, not more.
  ///
  /// What is *not* always correct on a Mac is iPhone behaviour, and that is
  /// the only question this getter answers: a sheet that rises from the bottom
  /// edge of the screen, a control sized for a thumb, an interaction that
  /// assumes a touchscreen. Those want a window-attached sheet, a pointer-sized
  /// target and a keyboard instead. There are only a few of them, which is why
  /// this is one narrow getter rather than a fourth [UiConventions] value.
  ///
  /// Faking `cupertino` from another OS deliberately does not fake this.
  /// `MUSICSYNC_UI` is for looking at Apple *styling* from a Windows desk, and
  /// a Windows build that started raising Mac window sheets because somebody
  /// left the flag set would be a preview switch changing the shipping app.
  static bool get isMacDevice => !kIsWeb && Platform.isMacOS;

  /// True when this is really Windows, regardless of any override.
  ///
  /// Used to route around engine bugs rather than styling choices — currently
  /// the only caller is the `Tooltip` widget, whose hover popup corrupts the
  /// Windows accessibility tree until it crashes the process. See
  /// https://github.com/flutter/flutter/issues/182444, still open. Faking
  /// `fluent` from another OS should not fake this: that override is for
  /// looking at Windows *styling*, not for reproducing a Windows-only crash.
  static bool get isWindowsDevice => !kIsWeb && Platform.isWindows;

  /// The device's major OS version, or null when it can't be determined.
  static final int? majorVersion = _versionOverride > 0
      ? _versionOverride
      : _readMajorVersion();

  /// The first iOS release built on Liquid Glass.
  static const int liquidGlassFrom = 26;

  /// Which surface material this device should be drawn with.
  ///
  /// An unknown version falls back to the flat blur: it is the look that has
  /// been correct for years and is merely dated on a newer OS, whereas glass
  /// on an older one is actively wrong.
  static AppleMaterial get material {
    if (!isCupertino) return AppleMaterial.frostedBlur;
    final version = majorVersion;
    if (version == null) return AppleMaterial.frostedBlur;
    return version >= liquidGlassFrom
        ? AppleMaterial.liquidGlass
        : AppleMaterial.frostedBlur;
  }

  static bool get usesLiquidGlass => material == AppleMaterial.liquidGlass;

  // ------------------------------------------------------------------ Windows

  /// Build 22000 is Windows 11; 22621 is 22H2, where Mica became documented.
  static const int windows11Build = 22000;
  static const int windows11ModernBuild = 22621;

  static final int? windowsBuild = _windowsBuildOverride > 0
      ? _windowsBuildOverride
      : _readWindowsBuild();

  /// Which Windows generation to draw for.
  ///
  /// An unreadable build number falls back to Windows 10 — square and solid,
  /// which looks merely plain on Windows 11 rather than broken, whereas
  /// assuming 11 on a 10 machine asks for materials that aren't there.
  static WindowsRelease get windowsRelease {
    final build = windowsBuild;
    if (build == null) return WindowsRelease.windows10;
    if (build >= windows11ModernBuild) return WindowsRelease.windows11Modern;
    if (build >= windows11Build) return WindowsRelease.windows11;
    return WindowsRelease.windows10;
  }

  /// True on a Windows that draws rounded windows and layered materials.
  ///
  /// False on every non-Windows platform, so it can gate shared widgets
  /// without each one checking the OS first.
  static bool get usesFluentMaterials =>
      !kIsWeb && Platform.isWindows && windowsRelease.isFluentEra;

  const AppPlatform._();
}
