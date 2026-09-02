/// Where the phone keeps the one secret it holds.
///
/// Pairing ends with the computer handing over a long-lived bearer token. That
/// token *is* the pairing: anything holding it can ask the computer for the
/// whole library. It used to sit in a column of the app's SQLite database,
/// which on a rooted or backed-up phone is a plain file.
///
/// On Android it now lives in the Keystore instead, where the key material
/// never leaves hardware-backed storage. Everywhere else this class is a
/// deliberate no-op: iOS could use the Keychain, but the iOS build carries no
/// entitlements at all — that is what lets it sign with a free Apple ID — and
/// Keychain access would add the first one. Windows is the desktop half, which
/// has to look tokens *up* by value to authenticate the phones talking to it,
/// so its copies cannot move out of the database at all.
///
/// The native half is `android/app/src/main/kotlin/.../SecretsBridge.kt`, and
/// it is this app's own rather than `flutter_secure_storage`. That package
/// does the same job, but its Windows implementation includes `<atlstr.h>`,
/// and ATL is not part of the Visual Studio workload this project asks for —
/// so depending on it broke the desktop build to serve a platform that never
/// calls any of this.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/device.dart';

/// Moves the pairing token between the database and the platform's key store.
class SecretStore {
  const SecretStore();

  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/secrets',
  );

  /// True on the platforms where a token is worth moving.
  static bool get isProtected => Platform.isAndroid;

  String _key(String deviceId) => 'pairing_token_$deviceId';

  Future<String?> _read(String key) async =>
      _channel.invokeMethod<String>('read', {'key': key});

  Future<void> _write(String key, String value) =>
      _channel.invokeMethod<void>('write', {'key': key, 'value': value});

  /// The device with its real token, wherever that is being kept.
  ///
  /// Also performs the one-way migration: a device still carrying its token in
  /// the database has it copied into the key store and returned, and the
  /// caller is expected to write the blanked row back with [protect]. Doing it
  /// on read rather than in a migration step means a phone that was paired
  /// before this existed keeps working without being re-paired.
  Future<PairedDevice?> reveal(PairedDevice? device) async {
    if (device == null || !isProtected) return device;

    try {
      final stored = await _read(_key(device.id));
      if (stored != null && stored.isNotEmpty) {
        return device.copyWith(token: stored);
      }

      // Nothing in the key store yet. If the database still has one, this is a
      // pairing made by an older build.
      if (device.token.isNotEmpty) {
        await _write(_key(device.id), device.token);
      }
      return device;
    } catch (error) {
      // A key store that will not open is not a reason to lose the pairing.
      // The database copy still works, and is what older builds used anyway.
      debugPrint('Secrets: could not be read ($error)');
      return device;
    }
  }

  /// The device as it should be written to the database.
  ///
  /// The token goes to the key store and the returned copy carries an empty
  /// one, so the value never reaches the SQLite file. On every other platform
  /// the device is handed straight back and nothing changes.
  Future<PairedDevice> protect(PairedDevice device) async {
    if (!isProtected || device.token.isEmpty) return device;

    try {
      await _write(_key(device.id), device.token);
      return device.copyWith(token: '');
    } catch (error) {
      // Better a token in the database than a pairing that cannot be used.
      debugPrint('Secrets: could not be written ($error)');
      return device;
    }
  }

  /// Forgets the token for a device that has been unpaired.
  Future<void> forget(String deviceId) async {
    if (!isProtected) return;
    try {
      await _channel.invokeMethod<void>('delete', {'key': _key(deviceId)});
    } catch (error) {
      debugPrint('Secrets: could not be cleared ($error)');
    }
  }
}
