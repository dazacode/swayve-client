import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/diagnostics/log.dart';
import 'package:music_sync/core/diagnostics/log_event.dart';
import 'package:music_sync/core/plugins/plugin_host_context.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

/// `PluginHostContext`'s permission-guarded getters, exercised the same way
/// every getter in `SwayvePermissionEnforcement`'s contract is meant to be:
/// reading the getter is what throws, synchronously, when the manifest's
/// granted permissions don't cover it.
///
/// `sessionCapture` is the one guarded by more than one permission —
/// `webview` *and* `external_auth` — so it is the only getter here worth a
/// dedicated file: it is the sole exercise of `guardAll` anywhere in this
/// app, and the only place a "one of two missing" case exists to prove.
void main() {
  late Directory storageDir;

  setUp(() {
    Log.resetForTest();
    storageDir = Directory.systemTemp.createTempSync(
      'swayve_plugin_host_context_',
    );
  });

  tearDown(() {
    Log.resetForTest();
    if (storageDir.existsSync()) storageDir.deleteSync(recursive: true);
  });

  PluginHostContext contextWith(Set<SwayvePermission> granted) =>
      PluginHostContext(
        pluginId: 'test.plugin',
        grantedPermissions: granted,
        storageDir: storageDir,
      );

  group('sessionCapture', () {
    test('throws when neither webview nor external_auth is granted', () {
      final context = contextWith(const {});

      expect(
        () => context.sessionCapture,
        throwsA(
          isA<SwayvePermissionDeniedException>().having(
            (e) => e.permission,
            'permission',
            SwayvePermission.webview,
          ),
        ),
      );
    });

    test('throws naming external_auth when only webview is granted', () {
      final context = contextWith(const {SwayvePermission.webview});

      expect(
        () => context.sessionCapture,
        throwsA(
          isA<SwayvePermissionDeniedException>().having(
            (e) => e.permission,
            'permission',
            SwayvePermission.externalAuth,
          ),
        ),
      );
    });

    test('throws naming webview when only external_auth is granted', () {
      final context = contextWith(const {SwayvePermission.externalAuth});

      expect(
        () => context.sessionCapture,
        throwsA(
          isA<SwayvePermissionDeniedException>().having(
            (e) => e.permission,
            'permission',
            SwayvePermission.webview,
          ),
        ),
      );
    });

    test('is reachable once both webview and external_auth are granted', () {
      final context = contextWith(const {
        SwayvePermission.webview,
        SwayvePermission.externalAuth,
      });

      // The permission gate is what this test is about; whether the
      // facility behind it can actually present a web view is a fact
      // about the platform this test runs on (see
      // `PluginHostContext.supportedEmbedsHere`) rather than about
      // permission enforcement, so it is only exercised, not asserted on.
      expect(() => context.sessionCapture, returnsNormally);
    });

    test('reading it does not require credentials or webView to also be '
        'granted', () {
      // The two permissions session capture needs are exactly webview and
      // external_auth — neither of the *other* two permission-gated
      // facilities' own grants leaks into this one.
      final context = contextWith(const {
        SwayvePermission.webview,
        SwayvePermission.externalAuth,
      });

      expect(() => context.credentials, returnsNormally);
      expect(() => context.webView, returnsNormally);
    });
  });

  test('plugin logger writes to the diagnostic ring with its plugin id', () {
    final context = contextWith(const {});

    context.log.info('Moving visuals ready');

    expect(Log.events, hasLength(1));
    expect(Log.events.single.subsystem, LogSubsystem.plugin);
    expect(Log.events.single.message, 'Moving visuals ready');
    expect(Log.events.single.data, <String, Object?>{'plugin': 'test.plugin'});
  });
}
