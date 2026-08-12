import 'dart:io';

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
      name = _friendlyName();
      db.setSetting(SettingKeys.deviceName, name);
    }

    return DeviceIdentity(id: id, name: name);
  }

  static Future<void> rename(AppDatabase db, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    db.setSetting(SettingKeys.deviceName, trimmed);
  }

  /// A sensible default name for this device.
  ///
  /// Uses the host name rather than a device-info plugin: it's the same string
  /// the user already recognises from their network, it needs no platform
  /// channel, and it keeps one fewer native dependency in the iOS build. The
  /// name is only a starting point — it's editable in Settings.
  static String _friendlyName() {
    try {
      var host = Platform.localHostname.trim();

      // Bonjour reports names like "Seans-iPhone.local".
      if (host.toLowerCase().endsWith('.local')) {
        host = host.substring(0, host.length - '.local'.length);
      }
      if (host.isNotEmpty) return host;
    } catch (_) {
      // Some sandboxes refuse the lookup; fall through.
    }
    return Platform.isIOS || Platform.isAndroid ? 'My Phone' : 'My Computer';
  }
}
