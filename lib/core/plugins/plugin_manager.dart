/// Owns the plugin lifecycle: importing a bundle, keeping the installed list
/// in step with the database, and starting or stopping the running instance
/// behind each row.
///
/// One class does persistence and notification, mirroring
/// `ArtistProfileService`: every mutator persists to [AppDatabase] first and
/// calls `notifyListeners()` after, so the settings screen is never showing
/// state the database disagrees with.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import '../database/app_database.dart';
import '../models/installed_plugin.dart';
import '../services/app_paths.dart';
import 'compiled_plugins.dart';
import 'plugin_bundle.dart';
import 'plugin_host_context.dart';

/// Raised by [PluginManager.inspect] when a bundle fails verification.
///
/// [message] is already the plain-English reason `plugin_bundle.dart`
/// produced — safe to show directly in a dialog or a `showAppMessage`.
class PluginBundleException implements Exception {
  const PluginBundleException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Owns every installed plugin: the database record, and — while it is
/// enabled — the running `SwayvePlugin` instance and its `PluginHostContext`.
class PluginManager extends ChangeNotifier {
  PluginManager({required AppDatabase database, required AppPaths paths})
    : _db = database,
      _paths = paths,
      _installed = database.plugins();

  final AppDatabase _db;
  final AppPaths _paths;

  List<InstalledPlugin> _installed;

  /// Every plugin that has been imported, whether or not it is enabled.
  List<InstalledPlugin> get installed => List.unmodifiable(_installed);

  bool _busy = false;
  bool get isBusy => _busy;

  String? _error;
  String? get error => _error;

  /// The running instance behind each enabled plugin's id.
  final Map<String, SwayvePlugin> _activePlugins = {};

  /// The host context handed to each running instance, kept so it can be
  /// disposed alongside the plugin it was built for.
  final Map<String, PluginHostContext> _activeContexts = {};

  void clearError() {
    if (_error == null) return;
    _error = null;
    notifyListeners();
  }

  /// Whether [id] currently has a running instance.
  bool isActive(String id) => _activePlugins.containsKey(id);

  /// Verifies the bundle at [filePath] and returns its manifest, with no
  /// side effects — nothing is persisted and nothing is activated.
  ///
  /// Used to drive the pre-import confirmation dialog, which needs the
  /// plugin's name and declared permissions before anything changes.
  /// Throws [PluginBundleException] when the bundle doesn't verify.
  Future<PluginManifest> inspect(String filePath) async {
    final result = await readPluginBundleFile(filePath);
    final manifest = result.manifest;
    if (manifest == null) {
      throw PluginBundleException(result.error!);
    }
    return manifest;
  }

  /// Verifies, activates and persists the bundle at [filePath].
  ///
  /// Nothing is written to the database unless activation succeeds: a bundle
  /// that verifies but whose plugin fails to initialize, or that this build
  /// has no compiled implementation for, leaves no trace — a broken plugin
  /// must never leave the host in a bad state.
  Future<void> importFromFile(String filePath) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      final result = await readPluginBundleFile(filePath);
      final manifest = result.manifest;
      if (manifest == null) {
        _error = result.error;
        return;
      }

      final activated = await _activate(
        id: manifest.id,
        name: manifest.name,
        grantedPermissions: manifest.permissionSet,
      );
      if (!activated) return;

      _db.upsertPlugin(
        InstalledPlugin(
          id: manifest.id,
          name: manifest.name,
          version: manifest.version,
          manifestJson: manifest.raw,
          enabled: true,
          installedAt: DateTime.now(),
        ),
      );
      _installed = _db.plugins();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Enables or disables an installed plugin.
  ///
  /// Enabling re-runs instantiate-and-initialize when the plugin isn't
  /// already active; disabling disposes the running instance without
  /// touching its database record or its on-disk storage. Either way the new
  /// state is persisted before listeners are notified.
  Future<void> setEnabled(String id, bool enabled) async {
    final record = _findInstalled(id);
    if (record == null || record.enabled == enabled) return;

    _busy = true;
    _error = null;
    notifyListeners();
    try {
      if (enabled) {
        final activated = await _activate(
          id: record.id,
          name: record.name,
          grantedPermissions: _permissionsOf(record),
        );
        if (!activated) return;
      } else {
        await _deactivate(id);
      }
      _db.setPluginEnabled(id, enabled);
      _installed = _db.plugins();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Disposes the running instance (if any), deletes the database record and
  /// wipes the plugin's isolated on-disk storage.
  Future<void> delete(String id) async {
    final record = _findInstalled(id);
    if (record == null) return;

    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await _deactivate(id);
      _db.deletePlugin(id);
      final dir = _paths.pluginDir(id);
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
      _installed = _db.plugins();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  // -------------------------------------------------------------- internals

  InstalledPlugin? _findInstalled(String id) {
    for (final plugin in _installed) {
      if (plugin.id == id) return plugin;
    }
    return null;
  }

  Set<SwayvePermission> _permissionsOf(InstalledPlugin record) => {
    for (final wire in record.permissions) ?SwayvePermission.fromWire(wire),
  };

  /// Instantiates the compiled plugin for [id], builds it a host context
  /// granting exactly [grantedPermissions], and initializes it.
  ///
  /// On any failure [_error] is set to a clear, specific message and nothing
  /// is added to the active maps — the caller is responsible for not
  /// persisting a record over a plugin that never actually started.
  Future<bool> _activate({
    required String id,
    required String name,
    required Set<SwayvePermission> grantedPermissions,
  }) async {
    final factory = kCompiledPluginFactories[id];
    if (factory == null) {
      _error =
          'This build of Swayve does not include a compiled '
          "implementation of '$name'.";
      return false;
    }

    final pluginDir = _paths.pluginDir(id);
    await pluginDir.create(recursive: true);

    final context = PluginHostContext(
      pluginId: id,
      grantedPermissions: grantedPermissions,
      storageDir: pluginDir,
    );
    final plugin = factory();
    try {
      await plugin.initialize(context);
    } catch (error) {
      context.dispose();
      _error = 'Could not start $name: ${_describeError(error)}';
      return false;
    }

    _activePlugins[id] = plugin;
    _activeContexts[id] = context;
    return true;
  }

  /// Disposes the running instance behind [id], if there is one. Safe to
  /// call when the plugin was never active.
  Future<void> _deactivate(String id) async {
    final plugin = _activePlugins.remove(id);
    final context = _activeContexts.remove(id);
    if (plugin != null) {
      try {
        await plugin.dispose();
      } catch (_) {
        // Teardown failing must not leave a plugin stuck "enabled" with no
        // running instance behind it — the caller persists disabled either
        // way.
      }
    }
    context?.dispose();
  }

  String _describeError(Object error) =>
      error is SwayvePluginException ? error.message : error.toString();

  @override
  void dispose() {
    for (final id in _activePlugins.keys.toList()) {
      unawaited(_deactivate(id));
    }
    super.dispose();
  }
}
