import 'dart:io';

/// Which half of the product this process is running as.
///
/// One codebase, two experiences: the desktop owns the music folder and serves
/// it; the phone syncs from it and plays offline.
enum AppRole {
  /// Windows (and later macOS/Linux): library source + LAN server.
  desktop,

  /// iOS (and later Android): synced library + player.
  mobile,
}

/// Overrides the automatic role. Set with
/// `flutter run --dart-define=MUSICSYNC_ROLE=mobile` to drive the phone
/// experience on a desktop machine — useful for testing both sides of the sync
/// on a single computer.
const _roleOverride = String.fromEnvironment('MUSICSYNC_ROLE');

/// Optional instance suffix so two processes on one machine keep separate
/// databases and storage: `--dart-define=MUSICSYNC_INSTANCE=b`.
const appInstanceSuffix = String.fromEnvironment('MUSICSYNC_INSTANCE');

AppRole detectAppRole() {
  switch (_roleOverride) {
    case 'mobile':
      return AppRole.mobile;
    case 'desktop':
      return AppRole.desktop;
  }
  if (Platform.isIOS || Platform.isAndroid) return AppRole.mobile;
  return AppRole.desktop;
}

extension AppRoleX on AppRole {
  bool get isDesktop => this == AppRole.desktop;
  bool get isMobile => this == AppRole.mobile;

  /// Folder name used to keep each role's data separate on disk.
  String get storageKey =>
      appInstanceSuffix.isEmpty ? name : '$name-$appInstanceSuffix';
}
