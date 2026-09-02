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

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import 'app_paths.dart';

/// Moves a plugin's credentials between the native key store and, when that
/// fails, a per-plugin plaintext fallback file.
class PluginSecretStore {
  const PluginSecretStore();

  static const MethodChannel _channel = MethodChannel(
    'dev.seanmusic.music_sync/secrets',
  );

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
      if (value != null && value.isNotEmpty) {
        _logRead(pluginId, key, 'key store', value);
        return value;
      }

      // Nothing in the native store. A value could still be sitting in the
      // fallback file from an earlier run where the native store was
      // unavailable, so that is checked before reporting "nothing at all".
      final fallback = await _readFallback(pluginId, key);
      _logRead(pluginId, key, 'fallback file', fallback);
      return fallback;
    } catch (error) {
      // A key store that will not open is not a reason to fail a sign-in
      // that the fallback file can still serve.
      Log.warn(
        LogSubsystem.plugin,
        'Key store read refused, trying the fallback file',
        data: {'plugin': pluginId, 'key': key},
        error: error,
      );
      _protection[pluginId] = false;
      final fallback = await _readFallback(pluginId, key);
      _logRead(pluginId, key, 'fallback file', fallback);
      return fallback;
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
      _logWrote(pluginId, key, 'key store', value);
    } catch (error) {
      Log.warn(
        LogSubsystem.plugin,
        'Key store write refused, using the fallback file',
        data: {'plugin': pluginId, 'key': key},
        error: error,
      );
      _protection[pluginId] = false;
      try {
        await _writeFallback(pluginId, key, value);
      } catch (fallbackError) {
        // Both backends refused, so this credential is not stored anywhere.
        // Rethrown rather than logged and swallowed: the settings screen
        // shows a failure when `writeSecret` throws, and silently accepting
        // a value that went nowhere is how somebody ends up certain they
        // configured a plugin that reports itself unconfigured.
        Log.error(
          LogSubsystem.plugin,
          'Credential could not be stored in either the key store or the '
          'fallback file',
          data: {'plugin': pluginId, 'key': key},
          error: fallbackError,
        );
        rethrow;
      }
      _logWrote(pluginId, key, 'fallback file', value);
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
      Log.warn(
        LogSubsystem.plugin,
        'Key store delete refused, clearing the fallback file only',
        data: {'plugin': pluginId, 'key': key},
        error: error,
      );
      _protection[pluginId] = false;
    }
    Log.info(
      LogSubsystem.plugin,
      'Credential cleared',
      data: {'plugin': pluginId, 'key': key},
    );
    // Cleared unconditionally, regardless of whether the native call above
    // succeeded: sign-out must remove whichever backend actually holds the
    // credential, and clearing a key that was never in the fallback file is
    // a harmless no-op.
    await _deleteFallback(pluginId, key);
  }

  // --------------------------------------------------------------- logging
  //
  // Every line below names the plugin, the setting and which backend
  // answered, and none of them carries the value. A credential in a
  // diagnostic report the user is invited to paste somewhere would be the
  // one bug worse than the one this logging exists to find, so the length is
  // the most a line ever says about the value itself — enough to tell a
  // whole cookie from a truncated paste, and useless to anybody reading it.
  //
  // These replaced `debugPrint`, which is stripped from a release build and
  // never reached `Log`'s ring, so the diagnostic report was silent about
  // the entire credential path. That silence is exactly what made "canvases
  // don't work on the phone" unanswerable from a report: the plugin's own
  // "no sp_dc cookie is set" line said what it saw, and nothing anywhere
  // said whether a value had ever been written, which backend took it, or
  // what happened when it was read back.

  /// Narrates a read, including the "nothing stored" answer — the case that
  /// most needs a line, since it is the one a plugin reports as unconfigured.
  ///
  /// Debug rather than info, unlike [_logWrote]: a write is a thing somebody
  /// did once and always worth a line, while a read is something a plugin may
  /// do on every request, and a credential path that floods the ring buffer
  /// would push out the playback lines a report is usually opened for. The
  /// once-per-launch summary in `PluginManager._storedSettings` is the info
  /// -level answer to "was it there", and this is the detail behind it for
  /// somebody who turned verbose logging on.
  void _logRead(String pluginId, String key, String backend, String? value) {
    if (value == null || value.isEmpty) {
      Log.debug(
        LogSubsystem.plugin,
        'Credential not set',
        data: {'plugin': pluginId, 'key': key, 'checked': backend},
      );
      return;
    }
    Log.debug(
      LogSubsystem.plugin,
      'Credential read',
      data: {
        'plugin': pluginId,
        'key': key,
        'from': backend,
        'length': value.length,
      },
    );
  }

  /// Narrates a write, and says plainly when it landed somewhere unprotected
  /// so [isProtected]'s answer is visible in a report rather than only to a
  /// UI nobody has written yet.
  void _logWrote(String pluginId, String key, String backend, String value) {
    Log.info(
      LogSubsystem.plugin,
      'Credential stored',
      data: {
        'plugin': pluginId,
        'key': key,
        'to': backend,
        'length': value.length,
        'protected': backend == 'key store',
      },
    );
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

  /// Everything the fallback file holds for [pluginId], or an empty map.
  ///
  /// Never throws, which is what makes [read] never throw. That is a
  /// contract, not a convenience — this class's whole reason for existing is
  /// that "the key store on this device would not answer" must not become
  /// "this plugin cannot be configured at all", and a `read` that throws
  /// where the key store failed *and* the fallback location is unavailable
  /// would be exactly that.
  ///
  /// [_fallbackFile] is inside the `try` for the same reason the decode is:
  /// it reaches `AppPaths.instance`, which throws outright when storage has
  /// not been initialised. On a running app it always has been — but the one
  /// caller that can hit this is the key store's own failure path, and a
  /// fallback that only works when nothing has gone wrong is not a fallback.
  Future<Map<String, Object?>> _readFallbackAll(String pluginId) async {
    try {
      final file = _fallbackFile(pluginId);
      if (!file.existsSync()) return {};
      final raw = await file.readAsString();
      if (raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, Object?> ? decoded : {};
    } catch (_) {
      // A file this process cannot make sense of — or cannot locate at all —
      // reads as empty rather than throwing, the same "possibly malformed"
      // contract `_JsonFileCredentialStore` already carries.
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
