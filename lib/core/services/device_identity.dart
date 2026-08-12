import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';

/// This installation's stable id and human-readable name.
///
/// The id is generated once and never changes, which is what lets the phone
/// re-find its computer after a DHCP lease hands out a different IP.
class DeviceIdentity {
  const DeviceIdentity({required this.id, required this.name});

  final String id;
  final String name;

  static Future<DeviceIdentity> load(AppDatabase db) async {
    var id = db.getSetting(SettingKeys.deviceId);
    if (id == null || id.isEmpty) {
      id = const Uuid().v4();
      db.setSetting(SettingKeys.deviceId, id);
    }

    var name = db.getSetting(SettingKeys.deviceName);
    if (name == null || name.isEmpty) {
      name = await _friendlyName();
      db.setSetting(SettingKeys.deviceName, name);
    }

    return DeviceIdentity(id: id, name: name);
  }

  static Future<void> rename(AppDatabase db, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    db.setSetting(SettingKeys.deviceName, trimmed);
  }

  /// Best available device name, falling back to something sensible rather
  /// than failing if the platform channel is unavailable.
  static Future<String> _friendlyName() async {
    try {
      final info = DeviceInfoPlugin();
      if (Platform.isWindows) {
        final windows = await info.windowsInfo;
        return windows.computerName;
      }
      if (Platform.isIOS) {
        final ios = await info.iosInfo;
        return ios.name;
      }
      if (Platform.isAndroid) {
        final android = await info.androidInfo;
        return '${android.manufacturer} ${android.model}';
      }
      if (Platform.isMacOS) {
        final mac = await info.macOsInfo;
        return mac.computerName;
      }
      if (Platform.isLinux) {
        final linux = await info.linuxInfo;
        return linux.prettyName;
      }
    } catch (_) {
      // Fall through to the generic name.
    }
    return Platform.isIOS || Platform.isAndroid ? 'My Phone' : 'My Computer';
  }
}
