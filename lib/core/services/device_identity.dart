import 'dart:io';

import 'package:android_id/android_id.dart';
import 'package:flutter/foundation.dart';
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

  /// Whether this id came from the operating system rather than being made up
  /// here. Shown on the diagnostics card, because the two behave differently
  /// when the app is reinstalled.
  static bool get isSystemAssigned => _systemAssigned;
  static bool _systemAssigned = false;

  static Future<DeviceIdentity> load(AppDatabase db) async {
    // Asked for on every load, not only when there is nothing stored. The
    // answer is also what decides whether the id already on disk *is* the
    // system's — reading that off "did we just generate one" would be true
    // once, on the first run, and false every time afterwards.
    final system = await _systemId();

    var id = db.getSetting(SettingKeys.deviceId);
    if (id == null || id.isEmpty) {
      id = system ?? const Uuid().v4();
      db.setSetting(SettingKeys.deviceId, id);
    }
    _systemAssigned = system != null && system == id;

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

  /// An id the operating system already keeps, where there is one.
  ///
  /// Only Android offers something usable. Its SSAID is scoped to this app and
  /// this user and survives the app being uninstalled and put back, so a phone
  /// that is reset up rejoins the pairing the computer already has for it
  /// instead of arriving as a second, identical-looking device. Apple's
  /// `identifierForVendor` deliberately does *not* survive that, so iOS keeps
  /// the generated UUID and nothing is gained by asking.
  ///
  /// Falls back to null on anything unexpected — a null here simply means a
  /// v4 UUID, which is what every build did before this existed.
  static Future<String?> _systemId() async {
    if (!Platform.isAndroid) return null;
    try {
      final ssaid = await const AndroidId().getId();
      if (ssaid == null || ssaid.isEmpty) return null;
      return ssaid;
    } catch (error) {
      debugPrint('Identity: no Android id available ($error)');
      return null;
    }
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

  /// What kind of machine this is, for a pairing partner to draw the right
  /// icon with — sent alongside the device id and name whenever this device
  /// pairs with or connects to another, over on `PairingPayload`'s wire shape
  /// in `library_client.dart`.
  ///
  /// Kept as a plain string on the wire rather than reusing the plugin SDK's
  /// own platform enum: that would tie the pairing protocol — which every
  /// build of every platform has to keep reading forever — to a package this
  /// core layer otherwise has no reason to depend on.
  static String currentPlatform() {
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return 'unknown';
  }
}
