import 'dart:io';

import '../update_checker.dart';

/// How this particular copy of Swayve was installed, which is a different
/// question from which operating system it is running on.
///
/// Linux is the reason this exists rather than a `Platform.isX` chain. The
/// same build ships three ways there, and only one of them can replace itself:
/// an AppImage is a single file the app owns and can swap, while a `.deb` or
/// `.rpm` is managed by the system package manager and updating it needs root
/// this app does not have and should not ask for. Same binary, same version,
/// completely different answer to "can you update yourself".
enum InstallKind {
  /// A folder of files the app can rewrite, unzipped wherever somebody put it.
  windowsFolder,

  /// A single self-contained file, its path in `$APPIMAGE`.
  linuxAppImage,

  /// Installed by dpkg or rpm. Updates belong to the package manager.
  linuxSystemPackage,

  /// An APK, replaceable in place by the system installer given permission and
  /// a matching signature.
  androidPackage,

  /// Sideloaded, and only re-installable by whatever sideloaded it.
  iosSideload,

  /// Anything else — macOS, a debug session, a platform this does not know.
  unknown;

  /// Whether the app can carry out the update itself, start to finish.
  ///
  /// False does not mean "no update": it means the last step belongs to
  /// somebody else — the package manager, or AltStore — and the app's job ends
  /// at handing it over.
  bool get canSelfInstall =>
      this == windowsFolder ||
      this == linuxAppImage ||
      this == androidPackage;
}

/// What this device is running, decided once.
///
/// `$APPIMAGE` is set by the AppImage runtime itself and holds the path of the
/// image that is executing, which makes it both the detection and the target:
/// there is no other reliable way to tell an AppImage apart from a `.deb`
/// install, since the binary inside is byte-identical.
InstallKind detectInstallKind({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  if (Platform.isWindows) return InstallKind.windowsFolder;
  if (Platform.isAndroid) return InstallKind.androidPackage;
  if (Platform.isIOS) return InstallKind.iosSideload;
  if (Platform.isLinux) {
    final image = env['APPIMAGE'];
    return image != null && image.isNotEmpty
        ? InstallKind.linuxAppImage
        : InstallKind.linuxSystemPackage;
  }
  return InstallKind.unknown;
}

/// The file in a release this device should take, and what to do with it.
class UpdateArtifact {
  const UpdateArtifact({required this.asset, required this.kind});

  final ReleaseAsset asset;
  final InstallKind kind;

  String get name => asset.name;
  Uri get url => asset.url;
  int get size => asset.size;
}

/// Picks the one file out of a release that this device can use.
///
/// Matching is on the file *name*, which is the only thing GitHub reliably
/// gives and the only thing the release workflow controls end to end. The
/// names come from `swayve-ci`'s release job and have been stable since beta
/// 2 — `Swayve-<tag>-<abi>.apk`, `-windows.zip`, `-unsigned.ipa`,
/// `Swayve-<version>-x86_64.AppImage`.
///
/// Returns null when nothing in the release fits, which happens for real and
/// must not be an error: a release still uploading its assets, a Linux
/// distribution package, an architecture that release skipped. The caller
/// falls back to sending somebody to the page, which always works.
UpdateArtifact? artifactFor(
  ReleaseInfo release, {
  required InstallKind kind,
  List<String> abis = const [],
}) {
  ReleaseAsset? firstWhere(bool Function(String lower) test) {
    for (final asset in release.assets) {
      if (test(asset.name.toLowerCase())) return asset;
    }
    return null;
  }

  final asset = switch (kind) {
    InstallKind.windowsFolder => firstWhere(
      (name) => name.endsWith('-windows.zip'),
    ),
    InstallKind.linuxAppImage => firstWhere(
      (name) => name.endsWith('.appimage'),
    ),
    InstallKind.androidPackage => _apkFor(release, abis),
    InstallKind.iosSideload => firstWhere((name) => name.endsWith('.ipa')),
    // A package manager's business. Named here rather than left to fall
    // through so that adding a `.deb` self-update later is a change to this
    // line rather than an archaeology exercise.
    InstallKind.linuxSystemPackage => null,
    InstallKind.unknown => null,
  };

  return asset == null ? null : UpdateArtifact(asset: asset, kind: kind);
}

/// The APK matching this phone's own processor, in the phone's order of
/// preference.
///
/// `Build.SUPPORTED_ABIS` is already ordered best-first by Android, so the
/// first one with a matching file wins. Taking the wrong one is not a
/// cosmetic mistake — an `armeabi-v7a` APK on an arm64 phone installs and runs
/// noticeably slower, and an `x86_64` one does not install at all.
///
/// With no ABI list at all — an older bridge, a platform channel that failed —
/// this deliberately returns nothing rather than guessing arm64. A guess that
/// is wrong downloads forty megabytes to fail at the install dialog, and the
/// releases page is a better answer than that.
ReleaseAsset? _apkFor(ReleaseInfo release, List<String> abis) {
  for (final abi in abis) {
    final suffix = '-${abi.toLowerCase()}.apk';
    for (final asset in release.assets) {
      if (asset.name.toLowerCase().endsWith(suffix)) return asset;
    }
  }
  return null;
}
