/// Where a plugin's own credentials are kept.
///
/// `SecretStore` solved this once, for exactly one secret: the pairing
/// token, keyed by device id. A plugin's credentials are the same problem
/// with an open-ended key space — a session cookie today, an OAuth refresh
/// token or an API key for whichever plugin needs one next — so this
/// generalizes the same channel and the same three methods rather than
/// inventing a second protocol next to it.
///
/// Every key that reaches the native side is namespaced `plugin:<id>:<key>`
/// before it leaves this class. A caller only ever supplies its own `key`;
/// it has no way to see or influence the `pluginId` half of the wire key, so
/// one plugin's secret can never collide with another's — and it can't
/// collide with `SecretStore`'s own `pairing_token_<deviceId>` keys either,
/// since those never carry the `plugin:` prefix at all.
///
/// Unlike `SecretStore`, this class does not treat "the native store
/// exists" as a static fact about the platform. Windows, Linux and iOS all
/// get real bridges now (`windows/runner/secrets_bridge.cc`, the handler in
/// `linux/runner/my_application.cc`, `ios/Runner/SecretsBridge.swift`), but
/// Linux has no keyring daemon running on some real installs — headless
/// boxes, minimal window managers — and iOS's Keychain access has never
/// shipped in this app before, so nothing has proven the free-signing build
/// really needs no entitlement for it. So every call tries the native
/// channel first and, only if that throws, falls back to a plaintext JSON
/// file inside the plugin's own storage directory — the same shape
/// `PluginHostContext`'s `_JsonFileCredentialStore` already writes, just
/// namespaced by plugin here instead of being handed a directory that is
/// already plugin-specific. A plugin's sign-in must never hard-fail just
/// because this device's key store is unavailable; the credential is still
/// safe from other plugins reading it even when it isn't safe from whoever
/// has read access to the disk.
///
/// [isProtected] reports which backend the last call for a given plugin
/// actually used, so a later UI can tell the user honestly whether their
/// credentials are hardware-protected on this device. That can't be a
/// static `Platform.isX` check the way `SecretStore.isProtected` is,
/// because on these three platforms whether it's true depends on runtime
/// conditions — a locked keyring, a rejected Keychain call — the app has no
/// way to know in advance.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'app_paths.dart';

/// Moves a plugin's credentials between the native key store and, when that
/// fails, a per-plugin plaintext fallback file.
class PluginSecretStore {
  const PluginSecretStore();

  static const MethodChannel _channel =
      MethodChannel('dev.seanmusic.music_sync/secrets');

  /// The filename fallback secrets are kept under, inside the plugin's own
  /// directory (`AppPaths.pluginDir(pluginId)`). Deliberately not
  /// `credentials.json` — that name belongs to
  /// `PluginHostContext`'s `_JsonFileCredentialStore`, a separate v1
  /// implementation this class does not touch and will eventually replace.
  static const String _fallbackFileName = 'secrets_fallback.json';

  /// Whether [pluginId]'s most recent secret-store call actually reached the
  /// native key store, as opposed to falling back to the plaintext file.
  /// `null` means no call has been made for this plugin yet in this
  /// process — there is nothing to report before that.
  static bool? isProtected(String pluginId) => _protection[pluginId];

  static final Map<String, bool> _protection = {};

  String _wireKey(String pluginId, String key) => 'plugin:$pluginId:$key';

  /// The stored value for [key] under [pluginId], or `null` if nothing has
  /// been written yet — from either backend.
  Future<String?> read(String pluginId, String key) async {
    final wireKey = _wireKey(pluginId, key);
    try {
      final value = await _channel.invokeMethod<String>('read', {
        'key': wireKey,
      });
      _protection[pluginId] = true;
      if (value != null && value.isNotEmpty) return value;

      // Nothing in the native store. A value could still be sitting in the
      // fallback file from an earlier run where the native store was
      // unavailable, so that is checked before reporting "nothing at all".
      return await _readFallback(pluginId, key);
    } catch (error) {
      // A key store that will not open is not a reason to fail a sign-in
      // that the fallback file can still serve.
      debugPrint('PluginSecretStore: read failed, falling back ($error)');
      _protection[pluginId] = false;
      return _readFallback(pluginId, key);
    }
  }

  /// Writes [value] for [key] under [pluginId].
  Future<void> write(String pluginId, String key, String value) async {
    final wireKey = _wireKey(pluginId, key);
    try {
      await _channel.invokeMethod<void>('write', {
        'key': wireKey,
        'value': value,
      });
      _protection[pluginId] = true;
      // A value that previously landed in the fallback file — because the
      // native store used to be unavailable — must not linger once the real
      // store accepts a fresh write. Two live copies of the same credential
      // is worse than one.
      await _deleteFallback(pluginId, key);
    } catch (error) {
      debugPrint('PluginSecretStore: write failed, falling back ($error)');
      _protection[pluginId] = false;
      await _writeFallback(pluginId, key, value);
    }
  }

  /// Deletes the stored value for [key] under [pluginId], from whichever
  /// backend actually holds it.
  Future<void> delete(String pluginId, String key) async {
    final wireKey = _wireKey(pluginId, key);
    try {
      await _channel.invokeMethod<void>('delete', {'key': wireKey});
      _protection[pluginId] = true;
    } catch (error) {
      debugPrint('PluginSecretStore: delete failed ($error)');
      _protection[pluginId] = false;
    }
    // Cleared unconditionally, regardless of whether the native call above
    // succeeded: sign-out must remove whichever backend actually holds the
    // credential, and clearing a key that was never in the fallback file is
    // a harmless no-op.
    await _deleteFallback(pluginId, key);
  }

  // -------------------------------------------------------------- fallback

  File _fallbackFile(String pluginId) => File(
    p.join(AppPaths.instance.pluginDir(pluginId).path, _fallbackFileName),
  );

  Future<String?> _readFallback(String pluginId, String key) async {
    final data = await _readFallbackAll(pluginId);
    final value = data[key];
    return value is String ? value : null;
  }

  Future<void> _writeFallback(String pluginId, String key, String value) async {
    final data = await _readFallbackAll(pluginId);
    data[key] = value;
    await _writeFallbackAll(pluginId, data);
  }

  Future<void> _deleteFallback(String pluginId, String key) async {
    final data = await _readFallbackAll(pluginId);
    if (!data.containsKey(key)) return;
    data.remove(key);
    await _writeFallbackAll(pluginId, data);
  }

  Future<Map<String, Object?>> _readFallbackAll(String pluginId) async {
    final file = _fallbackFile(pluginId);
    if (!file.existsSync()) return {};
    try {
      final raw = await file.readAsString();
      if (raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, Object?> ? decoded : {};
    } catch (_) {
      // A file this process cannot make sense of reads as empty rather than
      // throwing — the same "possibly malformed" contract
      // `_JsonFileCredentialStore` already carries.
      return {};
    }
  }

  Future<void> _writeFallbackAll(
    String pluginId,
    Map<String, Object?> data,
  ) async {
    final file = _fallbackFile(pluginId);
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(data));
  }
}
