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

import '../app_info.dart';
import '../database/app_database.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../models/installed_plugin.dart';
import '../services/app_paths.dart';
import '../services/plugin_secret_store.dart';
import 'compiled_plugins.dart';
import 'plugin_bundle.dart';
import 'plugin_host_context.dart';
import 'plugin_repository.dart';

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

/// How asking a repository about an installed plugin turned out.
///
/// Separate outcomes because they are separate sentences. "There is a newer
/// one", "you already have the newest", "that repository does not carry this
/// plugin" and "I could not read it" each send someone somewhere different,
/// and collapsing them into a bool would make the last two indistinguishable
/// from the second — telling somebody they are up to date when the truth is
/// that nothing could be reached is the one answer that is actively harmful.
enum PluginUpdateOutcome {
  /// The repository publishes a version newer than the installed one.
  updateAvailable,

  /// The repository's version is the installed one, or older.
  upToDate,

  /// The repository was read, and holds no plugin with this id.
  notInRepository,

  /// The repository could not be read at all.
  unreadable,
}

/// What [PluginManager.checkRepositoryForUpdate] found.
///
/// [plugin] is the repository's copy, present whenever one was found at all —
/// including when it is not newer, so a caller can say *which* version it
/// compared against rather than only that it lost.
typedef PluginUpdateCheck = ({
  PluginUpdateOutcome outcome,
  RepositoryPlugin? plugin,
  String? installedVersion,
});

/// Owns every installed plugin: the database record, and — while it is
/// enabled — the running `SwayvePlugin` instance and its `PluginHostContext`.
class PluginManager extends ChangeNotifier {
  PluginManager({
    required AppDatabase database,
    required AppPaths paths,
    Map<String, SwayvePluginFactory>? factories,
    Map<String, Map<String, Object?> Function()>? manifests,
    PluginRepositorySource? repository,
  }) : _db = database,
       _paths = paths,
       _factories = factories ?? kCompiledPluginFactories,
       _manifests = manifests ?? kCompiledPluginManifests,
       _repository = repository ?? PluginRepositorySource(),
       _installed = database.plugins() {
    _refreshCompiledManifests();
  }

  final AppDatabase _db;
  final AppPaths _paths;

  /// Where a pasted repository address is looked up. Injectable for the same
  /// reason [_factories] is: a test proving what the screen does with two
  /// plugins in one repository has no business reaching GitHub to get them.
  final PluginRepositorySource _repository;

  /// The manifest each compiled plugin was built from, by plugin id.
  ///
  /// Injectable alongside [_factories] and for the same reason: a test
  /// proving a stored manifest gets refreshed needs to control both halves of
  /// the comparison.
  final Map<String, Map<String, Object?> Function()> _manifests;

  /// What this build knows how to instantiate, by plugin id.
  ///
  /// Defaults to the compiled catalogue and is injectable for one reason: a
  /// test that wants to prove the *host's* behaviour — that a plugin's tracks
  /// become a library, that disabling one evicts its rows, that a search fans
  /// out and isolates a failure — needs a plugin that answers predictably and
  /// touches no network. Every real plugin reaches its own service by
  /// definition, so without this seam those tests would either be flaky or
  /// would not exist.
  final Map<String, SwayvePluginFactory> _factories;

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

  /// The host context behind [id]'s running instance, or null when it has
  /// none.
  ///
  /// This is the reader the registration lists on `PluginHostContext` were
  /// always waiting for — `PluginCatalog` asks through here for the providers
  /// a plugin registered during `initialize`. Exposed as the context rather
  /// than as nine provider getters so that adding a tenth capability to the
  /// SDK is not also a change to this class.
  ///
  /// Deliberately not the `SwayvePlugin` itself. Nothing outside this file has
  /// any business calling `initialize` or `dispose` on a running plugin, and
  /// the lifecycle stays this class's alone.
  PluginHostContext? contextFor(String id) => _activeContexts[id];

  /// Whether the plugin [pluginId] declared [capability] in its manifest.
  ///
  /// Read off [InstalledPlugin.capabilities] rather than whether the plugin
  /// is currently active — a capability is a fact about what a plugin *is*,
  /// declared once when it was packaged, not something that comes and goes
  /// with whether it happens to be running right now.
  ///
  /// False for an id with no installed match. That is the same "assume
  /// nothing" default every capability check in this app already applies to
  /// an id it does not recognise — a track whose plugin was since deleted
  /// still needs an honest answer to "can this be watched", not a crash.
  bool declaresCapability(String pluginId, SwayveCapability capability) =>
      _findInstalled(pluginId)?.capabilities.contains(capability.wireName) ??
      false;

  /// What [pluginId] declared itself to be as a source, or null when it
  /// declared nothing.
  ///
  /// Read off the stored manifest rather than off the running instance, and
  /// for the same reason [declaresCapability] is: this is a fact about what a
  /// plugin *is*, written down once when it was packaged, not something that
  /// comes and goes with whether it happens to be running. A search screen has
  /// to be able to draw the row for a source that is switched off — that is
  /// what a switched-off source looks like — and it cannot ask a plugin that
  /// is not there.
  ///
  /// The one field this deliberately does not answer honestly is
  /// [SwayveSourceDescriptor.availability], which always reads as whatever the
  /// manifest declared. Whether a service can answer *right now* is knowable
  /// only to a running plugin; the caller composing a `SearchSource` overlays
  /// what it knows — whether the plugin is enabled, whether it started, what
  /// the plugin last reported — on top of this. A manifest cannot have known,
  /// months earlier, what its service would be doing today, and treating its
  /// declared value as an observation would be the app repeating a claim
  /// nobody made.
  ///
  /// Null for an id nothing installed answers to, and for every plugin
  /// packaged before the block existed. That is not a gap to fill in: a plugin
  /// that never said it was a source is one the app should not be inventing a
  /// source row for.
  SwayveSourceDescriptor? sourceFor(String pluginId) {
    final record = _findInstalled(pluginId);
    if (record == null) return null;
    return SwayveSourceDescriptor.fromManifest(
      record.manifestJson['source'],
      capabilities: record.capabilities,
    );
  }

  /// Every installed plugin that declared itself a source, in [installed]
  /// order.
  ///
  /// The reader the search layer actually wants: it composes one source per
  /// place a query can go, and asking "which plugins are sources" one id at a
  /// time would mean it also had to know which ids exist. In [installed] order
  /// for the same reason [active] is — two runs of one search must not come
  /// back arranged differently.
  ///
  /// Disabled plugins are included. A source somebody switched off is still a
  /// source, and hiding it is how an interface loses the only affordance that
  /// would switch it back on.
  List<({InstalledPlugin plugin, SwayveSourceDescriptor source})>
  get declaredSources => [
    for (final record in _installed)
      if (SwayveSourceDescriptor.fromManifest(
            record.manifestJson['source'],
            capabilities: record.capabilities,
          )
          case final source?)
        (plugin: record, source: source),
  ];

  /// The human name [pluginId] was installed under, or [pluginId] itself when
  /// nothing installed answers to it.
  ///
  /// Reads [installed] rather than [PluginCatalog.libraries], because a
  /// source label has to name a plugin whether or not it happens to be
  /// enabled right now — a track sitting in an artist's or album's track list
  /// does not stop having come from somewhere just because that somewhere was
  /// since switched off.
  String nameFor(String pluginId) => _findInstalled(pluginId)?.name ?? pluginId;

  /// Every plugin that is running right now, paired with its context.
  ///
  /// In [installed] order, so a fan-out over plugins produces results in the
  /// same order the settings screen lists them and two runs of one search
  /// cannot come back differently arranged.
  List<({InstalledPlugin plugin, PluginHostContext context})> get active => [
    for (final record in _installed)
      if (_activeContexts[record.id] case final context?)
        (plugin: record, context: context),
  ];

  /// Called after a plugin stops running, so whatever the host cached on its
  /// behalf can be cleared out.
  ///
  /// A hook rather than a direct call into the catalogue, for the reason
  /// `LibraryStore.likeSink` is one: this class owns the plugin lifecycle and
  /// has no business knowing which parts of the app happen to keep something
  /// keyed by a plugin id. It fires for disabling and for deleting alike —
  /// both leave a plugin with no running instance, and cached rows for a
  /// plugin that cannot answer are rows nothing can play.
  ///
  /// [deleted] tells the two apart for anything that wants to keep a disabled
  /// plugin's storage but not a deleted one's.
  void Function(String pluginId, {required bool deleted})? onDeactivated;

  /// Starts every plugin that was left enabled, after a cold launch.
  ///
  /// Without this an installed, enabled plugin is a database row and nothing
  /// else: [importFromFile] and [setEnabled] are the only things that ever
  /// called `_activate`, so a plugin worked until the app was closed and then
  /// quietly stopped answering while still reading as switched on. Everything
  /// downstream — search, playback, the library it supplies — depends on there
  /// being a running instance, and there was none.
  ///
  /// Failures leave the record enabled. A plugin that could not start today
  /// because the network was down, or because this build no longer has
  /// compiled code for it, has not been uninstalled — and rewriting the row on
  /// its behalf would turn a bad launch into a setting somebody has to find
  /// and put back. What it does do is report the first failure through
  /// [error], so the settings screen can say which one.
  ///
  /// Runs one plugin at a time rather than all at once. `initialize` has an
  /// eight-second budget of its own and a handful of plugins racing each other
  /// through startup is how one slow one makes the others look slow too.
  Future<void> restore() async {
    final enabled = _installed.where((p) => p.enabled).toList();
    if (enabled.isEmpty) return;

    _busy = true;
    notifyListeners();
    try {
      for (final record in enabled) {
        if (_activePlugins.containsKey(record.id)) continue;
        await _activate(
          id: record.id,
          name: record.name,
          grantedPermissions: _permissionsOf(record),
          sessionCaptureManifest: record.sessionCaptureManifest,
        );
      }
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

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
      await _install(manifest);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Every plugin a public GitHub repository publishes, or an empty list with
  /// [error] set to the reason there are none.
  ///
  /// The reason is reported through [error] rather than thrown because that is
  /// what every other failure on this class does, and because "no plugin in
  /// that repository" is an ordinary answer to an ordinary question — the
  /// screen shows the sentence and stays where it is.
  ///
  /// Nothing is installed by asking. What comes back is a set of manifests to
  /// show somebody, and [importManifest] is what acts on the one they pick.
  Future<List<RepositoryPlugin>> discoverInRepository(String input) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      return await _repository.discover(input);
    } on PluginRepositoryException catch (error) {
      _error = error.message;
      return const [];
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Whether this build carries compiled code for [id].
  ///
  /// The distinction the update check turns on. A `runtime: compiled` plugin's
  /// Dart is linked into this binary, so a repository can offer a newer
  /// *manifest* but not newer *code* — updating one without the other would
  /// declare settings nothing reads. For those, a newer version in the
  /// repository is a reason to update the app, and the only reason.
  bool isCompiledInto(String id) => _factories.containsKey(id);

  /// The repository [id] was last checked against, if it has been.
  ///
  /// Kept in `settings` rather than on the plugin row: it is a note about how
  /// somebody likes to check for updates, not part of what the plugin *is*,
  /// and putting it in `manifest_json` would put it in the thing
  /// [_refreshCompiledManifests] overwrites.
  String? updateSourceFor(String id) => _db.getSetting(_updateSourceKey(id));

  static String _updateSourceKey(String id) => 'plugin_update_source:$id';

  /// Asks a GitHub repository whether it publishes a newer [pluginId].
  ///
  /// Nothing is installed by asking, exactly as with [discoverInRepository] —
  /// this reads a manifest and compares a version string. Applying what it
  /// found is [importManifest], and for a compiled plugin that is deliberately
  /// not offered; see [isCompiledInto].
  ///
  /// The repository is remembered on any answer that means it was readable, so
  /// the next check does not ask somebody to paste the same address again. It
  /// is remembered even when the answer is [PluginUpdateOutcome.upToDate],
  /// because "already current" is exactly the address worth keeping.
  Future<PluginUpdateCheck> checkRepositoryForUpdate({
    required String pluginId,
    required String input,
  }) async {
    final installed = _installed.where((p) => p.id == pluginId).firstOrNull;
    final current = installed?.version;

    final found = await discoverInRepository(input);
    if (found.isEmpty) {
      // discoverInRepository has already put the reason in `error`.
      return (
        outcome: PluginUpdateOutcome.unreadable,
        plugin: null,
        installedVersion: current,
      );
    }

    final match = found
        .where((candidate) => candidate.manifest.id == pluginId)
        .firstOrNull;
    if (match == null) {
      _db.setSetting(_updateSourceKey(pluginId), input);
      return (
        outcome: PluginUpdateOutcome.notInRepository,
        plugin: null,
        installedVersion: current,
      );
    }

    _db.setSetting(_updateSourceKey(pluginId), input);
    final newer =
        current == null || isNewerVersion(match.manifest.version, current);
    return (
      outcome: newer
          ? PluginUpdateOutcome.updateAvailable
          : PluginUpdateOutcome.upToDate,
      plugin: match,
      installedVersion: current,
    );
  }

  /// Activates and persists an already-verified [manifest].
  ///
  /// The other half of [importFromFile], for a manifest that did not come out
  /// of a file on this device: `plugin_repository.dart` reads one from a public
  /// GitHub repository, and by the time it has one it has applied exactly the
  /// checks a bundle's manifest is held to (`parsePluginManifest`, the same
  /// function the bundle reader runs).
  ///
  /// What it does *not* skip is any part of installing: the same compiled
  /// implementation has to exist, the same `initialize` has to succeed, and
  /// nothing is written down unless it did. A plugin whose code this build was
  /// not compiled against is refused here with the same sentence however its
  /// manifest arrived — which is the honest answer, since a manifest fetched
  /// from a repository brings no runnable code with it and never could.
  Future<void> importManifest(PluginManifest manifest) async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await _install(manifest);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Brings every stored manifest back into line with the code this build
  /// actually runs.
  ///
  /// A compiled plugin arrives as two halves that age apart. Its Dart code is
  /// linked into this binary and is therefore always current. Its manifest
  /// came out of a `.swayveplugin` bundle somebody imported once and was
  /// snapshotted into the database, where nothing has touched it since —
  /// [_install] is the only writer, and it runs on import, not on update.
  ///
  /// So an app update ships new plugin code against an old manifest, and the
  /// two disagree about what the plugin is. The damage is quiet and specific:
  /// the settings screen renders its fields from the stored manifest, so a
  /// setting added in the new version has no field, its value reads empty
  /// forever, and whatever depends on it does nothing. Nothing throws,
  /// because nothing failed — `visuals` gaining a `spotify_sp_dc` setting is
  /// exactly this, and would have presented as "canvases don't work" with an
  /// empty log.
  ///
  /// When the two disagree the manifest is the wrong one, by definition: the
  /// code is what is about to run. So the bundled manifest wins.
  ///
  /// Runs in the constructor, before anything can read [installed], because a
  /// screen built from a stale row would be built once and not rebuilt by a
  /// later correction.
  ///
  /// What it deliberately does not touch:
  ///
  /// * A plugin with no compiled manifest. Absence means "nothing fresher to
  ///   offer", never "declares nothing" — a plugin imported from outside the
  ///   first-party catalogue keeps the manifest it shipped with.
  /// * `enabled`. A refresh is not an install and must not switch a plugin
  ///   somebody turned off back on. [AppDatabase.upsertPlugin] preserves
  ///   `installed_at` on conflict for the same reason: this plugin was
  ///   installed when it was installed.
  /// * Granted permissions. A manifest that now asks for more than the user
  ///   agreed to is a re-consent problem rather than a staleness one, and
  ///   silently widening a grant here would be the worst possible answer to
  ///   it. [_heldToGrant] is what keeps that true — the fresh manifest is
  ///   stored with its permission list held to what was already agreed, and
  ///   the difference is parked in [pendingPermissionsFor] until somebody
  ///   says yes to it.
  void _refreshCompiledManifests() {
    bool changed = false;
    for (final record in _installed) {
      final bundled = _manifests[record.id];
      if (bundled == null) continue;

      final Map<String, Object?> fresh = bundled();
      if (fresh.isEmpty) continue;
      final held = _heldToGrant(
        fresh,
        record.permissions.toSet(),
        id: record.id,
      );
      if (_deepEquals(held, record.manifestJson)) continue;

      _db.upsertPlugin(
        InstalledPlugin(
          id: record.id,
          name: held['name'] is String ? held['name']! as String : record.name,
          version: held['version'] is String
              ? held['version']! as String
              : record.version,
          manifestJson: held,
          enabled: record.enabled,
          installedAt: record.installedAt,
        ),
      );
      changed = true;
    }
    if (changed) _installed = _db.plugins();
  }

  /// [manifest], with its permission list held to what [granted] covers.
  ///
  /// The stored manifest is not a description of the plugin — it is also the
  /// grant. [InstalledPlugin.permissions] reads `manifest_json`, and
  /// [_permissionsOf] turns exactly that into the permission set the host
  /// context enforces, so writing a fresher manifest verbatim would hand the
  /// plugin every permission its new version thought to ask for, with no
  /// prompt and no record that anything widened. A first-party id is not a
  /// reason to skip consent: "the code shipped with the app" says nothing
  /// about whether this person agreed to it reaching the network.
  ///
  /// So everything else in the fresh manifest wins — the settings a new
  /// version declares are exactly what the refresh exists to deliver — and
  /// the permissions alone stay where they were. Anything newly declared is
  /// recorded in [_pendingPermissions] for [grantPendingPermissions], which
  /// is the only way it is ever granted.
  ///
  /// A permission the new manifest no longer declares drops out with it: the
  /// grant is an intersection, never a union, so this can only ever narrow.
  Map<String, Object?> _heldToGrant(
    Map<String, Object?> manifest,
    Set<String> granted, {
    required String id,
  }) {
    final declared =
        (manifest['permissions'] as List<Object?>?)?.whereType<String>().toList(
          growable: false,
        ) ??
        const <String>[];

    final withheld = [
      for (final wire in declared)
        if (!granted.contains(wire)) wire,
    ];
    if (withheld.isEmpty) {
      _pendingPermissions.remove(id);
      return manifest;
    }

    _pendingPermissions[id] = withheld;
    return {
      ...manifest,
      'permissions': [
        for (final wire in declared)
          if (granted.contains(wire)) wire,
      ],
    };
  }

  /// What each plugin's compiled code now asks for that nobody has agreed to.
  ///
  /// Written by [_heldToGrant] on every refresh and import, and cleared by
  /// [grantPendingPermissions]. Not persisted: it is derived from the stored
  /// manifest and the compiled one, both of which outlive the process, so it
  /// is recomputed at construction rather than remembered.
  final Map<String, List<String>> _pendingPermissions = {};

  /// The permissions [id]'s compiled code declares that its record was never
  /// granted, in wire spelling. Empty when there is nothing to ask about.
  List<String> pendingPermissionsFor(String id) =>
      List.unmodifiable(_pendingPermissions[id] ?? const <String>[]);

  /// Whether any installed plugin is waiting on a permission decision.
  bool get hasPendingPermissions => _pendingPermissions.isNotEmpty;

  /// Widens [id]'s grant to everything its compiled manifest declares.
  ///
  /// The other half of [_heldToGrant], and the only caller that may write a
  /// permission nobody had before — so it must only ever be reached from a
  /// place the user has just said yes in. It is deliberately not folded into
  /// the refresh: a grant that widens because the app restarted is precisely
  /// what this pair exists to prevent.
  ///
  /// A running plugin is restarted against the wider grant, because a host
  /// context is built once with the permissions it will enforce for its whole
  /// life — a plugin already up would otherwise keep the narrow set until the
  /// next launch and the consent would appear not to have worked.
  Future<void> grantPendingPermissions(String id) async {
    final record = _findInstalled(id);
    final compiled = _manifests[id]?.call();
    if (record == null || compiled == null || compiled.isEmpty) return;
    if (!_pendingPermissions.containsKey(id)) return;

    _pendingPermissions.remove(id);
    _db.upsertPlugin(
      InstalledPlugin(
        id: record.id,
        name: compiled['name'] is String
            ? compiled['name']! as String
            : record.name,
        version: compiled['version'] is String
            ? compiled['version']! as String
            : record.version,
        manifestJson: compiled,
        enabled: record.enabled,
        installedAt: record.installedAt,
      ),
    );
    _installed = _db.plugins();

    final widened = _findInstalled(id);
    if (widened != null && widened.enabled && _activePlugins.containsKey(id)) {
      await _deactivate(id);
      await _activate(
        id: widened.id,
        name: widened.name,
        grantedPermissions: _permissionsOf(widened),
        sessionCaptureManifest: widened.sessionCaptureManifest,
      );
    }
    notifyListeners();
  }

  /// Starts [manifest]'s plugin and, only if it started, records it.
  ///
  /// Nothing is written to the database unless activation succeeds: a manifest
  /// that verifies but whose plugin fails to initialize, or that this build has
  /// no compiled implementation for, leaves no trace — a broken plugin must
  /// never leave the host in a bad state.
  Future<void> _install(PluginManifest manifest) async {
    final activated = await _activate(
      id: manifest.id,
      name: manifest.name,
      grantedPermissions: manifest.permissionSet,
      sessionCaptureManifest:
          manifest.raw['session_capture'] as Map<String, Object?>?,
    );
    if (!activated) return;

    // A first-party bundle describes the plugin as it was when the bundle was
    // published; the compiled manifest describes the code that just started.
    // When they disagree the bundle is the stale one, exactly as in
    // [_refreshCompiledManifests] — a published `.swayveplugin` can be months
    // behind the plugin linked into this binary, and importing one would
    // otherwise write a manifest describing a version of the plugin that is
    // not the one now running.
    //
    // This is what made the startup refresh insufficient on its own: a person
    // who imported a stale bundle *after* launch got the old manifest written
    // over a database the refresh had already been through, and had to relaunch
    // before a newly-declared setting appeared.
    //
    // Only ids this build compiled in are eligible, so nothing here can
    // substitute a manifest for a plugin whose code did not ship with the app.
    //
    // The permissions stay the bundle's, because the bundle's are what the
    // import sheet listed and what the person tapping Install agreed to. A
    // compiled manifest that asks for more than the sheet showed is held to
    // that agreement by [_heldToGrant] and parked in [pendingPermissionsFor]
    // — the same treatment the startup refresh gives it, for the same reason:
    // consent is about what somebody was shown, not about which copy of the
    // manifest happens to be fresher.
    final compiled = _manifests[manifest.id]?.call();
    final useCompiled = compiled != null && compiled.isNotEmpty;
    final stored = useCompiled
        ? _heldToGrant(compiled, manifest.permissions.toSet(), id: manifest.id)
        : manifest.raw;

    _db.upsertPlugin(
      InstalledPlugin(
        id: manifest.id,
        name: stored['name'] is String
            ? stored['name']! as String
            : manifest.name,
        version: stored['version'] is String
            ? stored['version']! as String
            : manifest.version,
        manifestJson: stored,
        enabled: true,
        installedAt: DateTime.now(),
      ),
    );
    _installed = _db.plugins();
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
          sessionCaptureManifest: record.sessionCaptureManifest,
        );
        if (!activated) return;
      } else {
        await _deactivate(id);
        onDeactivated?.call(id, deleted: false);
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
      await _revokeCredentials(id);
      await _deactivate(id);
      onDeactivated?.call(id, deleted: true);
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
    Map<String, Object?>? sessionCaptureManifest,
  }) async {
    final factory = _factories[id];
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
      settings: await _storedSettings(id),
      sessionCaptureManifest: sessionCaptureManifest,
    );
    final plugin = factory();
    try {
      await plugin.initialize(context);
    } catch (error) {
      context.dispose();
      _error = _describeStartFailure(error, name, id: id);
      return false;
    }

    _activePlugins[id] = plugin;
    _activeContexts[id] = context;
    return true;
  }

  /// Every setting [id] has a stored value for, ready for the context to hand
  /// the plugin through `SwayveSettingsView.value`.
  ///
  /// Only `secret` settings, because `secret` is the only kind the host
  /// renders a field for — see `InstalledPlugin.secretSettings` for why that
  /// asymmetry exists — so it is the only kind anything could have been
  /// stored under. A plugin asking for any other declared setting gets the
  /// same null it always did, which is the honest answer.
  ///
  /// Read here, at activation, rather than on demand: `value` is synchronous
  /// by contract and the key store is not, so somebody has to do the waiting,
  /// and the one moment a plugin is guaranteed not to be mid-request is
  /// before it has started. Everything written *after* this point reaches the
  /// same view through the context's own credential store — see
  /// `PluginHostContext`'s constructor.
  ///
  /// A key with nothing stored under it is left out rather than mapped to
  /// null, which is the same thing to `value` and keeps "never set" a single
  /// state. A plugin being installed for the first time has no record here
  /// yet and so gets nothing, which is exactly right: there has been nowhere
  /// to type a credential in.
  Future<Map<String, Object?>> _storedSettings(String id) async {
    const store = PluginSecretStore();
    final record = _findInstalled(id);
    if (record == null) return const {};

    final settings = <String, Object?>{};
    final declared = <String>[];
    for (final setting in record.secretSettings) {
      final key = setting['id'];
      if (key is! String) continue;
      declared.add(key);
      final value = await store.read(id, key);
      if (value != null) settings[key] = value;
    }

    // The one line that explains a plugin's own "ready, in order" line.
    //
    // A plugin narrates which of its sources stood up, and every source that
    // needs a credential stands aside silently when it has none — so a
    // report shows the consequence ("credential-free TIDAL catalog") with
    // nothing anywhere saying whether a credential was ever stored, or
    // stored and then not read back. Those are different faults with the
    // same symptom: the first is somebody who has not filled the field in,
    // the second is a key store that took a write and returned nothing on
    // the next launch, and only this line tells them apart.
    //
    // Names only. See `PluginSecretStore`'s logging section for why no value
    // and no length reaches a line at this level.
    if (declared.isNotEmpty) {
      final present = settings.keys.toList();
      final missing = declared
          .where((key) => !settings.containsKey(key))
          .toList();
      Log.info(
        LogSubsystem.plugin,
        'Plugin credentials seeded',
        data: {
          'plugin': id,
          'set': present.isEmpty ? 'none' : present.join(','),
          'unset': missing.isEmpty ? 'none' : missing.join(','),
          'protected': PluginSecretStore.isProtected(id) ?? false,
        },
      );
    }
    return settings;
  }

  /// Deletes whatever credential [id]'s own auth provider holds, before that
  /// plugin is torn down.
  ///
  /// Only called from [delete], never from [setEnabled]'s disable path: a
  /// disabled plugin still owns its credential slot, and switching it back on
  /// has to find the same session there — exactly like re-enabling a paired
  /// computer, which does not re-pair it. Deleting a plugin is different: its
  /// whole storage directory is about to be wiped (see [delete]), and a
  /// credential that outlived the plugin holding it would be a session
  /// nothing in this app can ever sign out of again.
  ///
  /// `SwayveAuthProvider.signOut` is documented to succeed even offline and
  /// to clear every stored credential, which is what makes calling it here —
  /// rather than reaching into the credential store directly — the actual
  /// deletion: this closes `permissions.md`'s "specified as a host
  /// obligation, not yet implemented" gap for credential revocation.
  ///
  /// Best-effort, like every other teardown step in this class (see
  /// [_deactivate]): a plugin whose `signOut()` throws must not be the reason
  /// an uninstall the user asked for gets stuck half done.
  Future<void> _revokeCredentials(String id) async {
    final providers = _activeContexts[id]?.registeredAuthProviders ?? const [];
    for (final provider in providers) {
      try {
        await provider.signOut();
      } catch (_) {
        // See doc comment above — sign-out failing must not block uninstall.
      }
    }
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

  /// Why a plugin would not start, said to the person who just switched it on.
  ///
  /// This used to be `error.message` for an SDK failure and `error.toString()`
  /// for anything else, appended to `'Could not start <name>: '`. Both halves
  /// were wrong for the place it is shown. `SwayvePluginException.message` is
  /// documented by the SDK as developer-facing — the host is what turns a
  /// failure into copy — and `toString()` on anything else puts a class name
  /// on a settings screen. What is switched on here instead is the stable
  /// [SwayvePluginException.code], which exists for exactly this and is the
  /// same thing `PluginCatalog` reads when a running plugin fails a call.
  ///
  /// Every branch logs the failure whole, because a plugin that will not start
  /// is the single hardest thing to diagnose from a bug report: the person who
  /// hit it has nothing to describe beyond a switch that flicked back.
  String _describeStartFailure(
    Object error,
    String name, {
    required String id,
  }) {
    final code = error is SwayvePluginException ? error.code : null;

    Log.error(
      LogSubsystem.plugin,
      'Plugin failed to start',
      data: {'plugin': id, 'code': ?code},
      error: error,
    );

    return switch (code) {
      'plugin_auth_required' => 'Sign in to $name before switching it on.',
      'incompatible_api' => '$name needs a newer version of Swayve.',
      'permission_denied' =>
        "$name asked for something it isn't allowed to do, so it was left "
            'off.',
      'plugin_unavailable' || 'plugin_timeout' =>
        "$name didn't answer when it started up. Try switching it on again.",
      _ =>
        "$name couldn't be started. Try switching it on again, or remove "
            'it and add it back.',
    };
  }

  @override
  void dispose() {
    for (final id in _activePlugins.keys.toList()) {
      unawaited(_deactivate(id));
    }
    _repository.dispose();
    super.dispose();
  }
}

/// Structural equality for two decoded JSON documents.
///
/// Hand-written rather than `package:collection`'s `DeepCollectionEquality`
/// to avoid adding a dependency for one comparison, and used rather than
/// comparing `jsonEncode` output because two encodings of the same document
/// can differ on key order alone — which would make every startup rewrite
/// every manifest to the value it already held.
bool _deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key)) return false;
      if (!_deepEquals(entry.value, b[entry.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
