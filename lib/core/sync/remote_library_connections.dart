import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../mobile/connection/library_client.dart';
import '../../mobile/storage/storage_manager.dart';
import '../../mobile/sync/like_outbox.dart';
import '../../mobile/sync/sync_engine.dart';
import '../../mobile/sync/sync_run.dart';
import '../app_info.dart';
import '../audio/sync_profile.dart';
import '../database/app_database.dart';
import '../diagnostics/log.dart';
import '../diagnostics/log_event.dart';
import '../models/device.dart';
import '../models/invite.dart';
import '../models/music_library.dart';
import '../models/sync_status.dart';
import '../models/track.dart';
import '../models/track_availability.dart';
import '../networking/discovery.dart';
import '../networking/protocol.dart';
import '../networking/subnet_scanner.dart';
import '../services/app_paths.dart';
import '../services/device_identity.dart';
import '../services/library_store.dart';
import '../services/secret_store.dart';

/// Everything about being a *client* of somebody else's library — device
/// count agnostic, and shared by whichever role is doing the connecting.
///
/// Extracted out of what used to be all of `MobileController`, because a
/// phone was never the only thing that could stand in this position: a
/// desktop that hosts its own library can now, at the same time, connect out
/// to another desktop's — Mac↔Mac, Mac↔Windows, PC↔PC. Everything here reads
/// the same either way: a list of registered computers, which of them are
/// answering, pairing with a new one, and pulling music down.
///
/// What stays outside this class, on each side's own controller, is the
/// device-*specific* half: a phone's background-time bookkeeping and Lock
/// Screen activity, its plugin libraries, and its notion of "the one computer
/// the Sync screen is pointed at" showing up in the *composed* list of
/// libraries alongside this device's own. This class only ever knows about
/// the computers it is a client of.
class RemoteLibraryConnections extends ChangeNotifier {
  RemoteLibraryConnections({
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    required this.identity,
    StorageManager? storage,
    // Not part of the plan's own sketch of this constructor, and needed all
    // the same: `devices` means "who I connect out to" on a phone and "who
    // paired in to me" on a desktop that only ever hosted, so a desktop that
    // now does both at once needs its *outbound* half — this class's whole
    // subject — pointed at the new `remote_computers` table instead, leaving
    // `devices` to keep meaning "who paired in to me" there. A phone's
    // outbound registry has always lived in `devices` and stays there, so
    // nothing already paired moves or is silently forgotten on upgrade.
    bool useRemoteComputersTable = false,
    // Called wherever the moved-in half of `MobileController` used to call
    // its own `_applyVisibility` directly: after a connection settles, after
    // a library is hidden or shown, after a pairing finishes, after a device
    // is forgotten, and after a download changes what is on disk. Left null
    // by a caller with no such notion of its own (desktop, today).
    //
    // Not folded into a plain `notifyListeners` forward because the two fire
    // at very different rates. This library's own downloads report progress
    // many times a second, and recomputing what a whole library's tracks are
    // hidden for on every one of those ticks — which is what applying
    // visibility does — would be exactly the stutter this codebase has
    // already been at pains to avoid elsewhere (see `MobileController
    // ._onPluginsChanged`). So visibility is only recomputed at the moments
    // that can actually have changed it.
    this.onLibraryVisibilityChanged,
  }) : _db = database,
       _library = library,
       _storage = storage,
       _table = useRemoteComputersTable
           ? _DeviceTable.remoteComputers(database)
           : _DeviceTable.devices(database),
       _engine = SyncEngine(database: database, library: library, paths: paths);

  final AppDatabase _db;
  final LibraryStore _library;
  DeviceIdentity identity;
  final StorageManager? _storage;
  final _DeviceTable _table;
  final SyncEngine _engine;

  final VoidCallback? onLibraryVisibilityChanged;

  static const _discovery = DiscoveryClient();
  static const _scanner = SubnetScanner();

  /// Keeps the pairing token out of the database on the platforms that offer
  /// somewhere better. A no-op everywhere else.
  final SecretStore _secrets = SecretStore();

  /// Every computer this device is registered with, newest pairing first.
  List<PairedDevice> _devices = const [];

  /// What each registered computer's connection looks like right now.
  final Map<String, LinkState> _links = {};

  /// What each registered library last said it speaks.
  final Map<String, int> _protocols = {};

  /// The computer the sync controls act on — see [primaryDevice].
  PairedDevice? _primary;

  SyncStatus _sync = const SyncStatus();
  SyncPlan? _plan;
  String? _error;
  bool _busy = false;
  DateTime? _lastCheckedAt;
  Compatibility _updateNeeded = Compatibility.ok;
  String _serverVersion = '';

  bool _stopping = false;

  // ------------------------------------------------------------------ state

  /// The computer the sync controls act on, when one is registered.
  ///
  /// Falls back to the most recently paired computer, which is what a single
  /// registry always meant before more than one could be held at once.
  PairedDevice? get primaryDevice => _primary;

  /// How this device stands with its [primaryDevice].
  LinkState get link =>
      _primary == null ? LinkState.unpaired : linkFor(_primary!.id);

  SyncStatus get syncStatus => _sync;
  SyncPlan? get plan => _plan;
  String? get error => _error;
  bool get isBusy => _busy;
  bool get isPaired => _primary != null;
  DateTime? get lastCheckedAt => _lastCheckedAt;

  // ------------------------------------------------------------- the registry

  /// Every computer this device is paired with.
  List<PairedDevice> get devices => _devices;

  /// How this device stands with one registered computer.
  LinkState linkFor(String deviceId) => _links[deviceId] ?? LinkState.offline;

  /// True when [deviceId] answered the last time we asked, and can therefore
  /// serve audio right now.
  bool isReachable(String deviceId) => _links[deviceId] == LinkState.connected;

  /// How many registered computers are answering.
  int get connectedCount => _devices.where((d) => isReachable(d.id)).length;

  PairedDevice? registeredDevice(String? id) {
    if (id == null) return null;
    for (final device in _devices) {
      if (device.id == id) return device;
    }
    return null;
  }

  // ------------------------------------------------------------- the libraries

  /// One registered computer, seen as a library.
  ///
  /// The count prefers what the computer itself said over what the mirror
  /// holds, and falls back to the mirror when it has said nothing yet.
  MusicLibrary libraryForDevice(PairedDevice device) {
    final count = device.trackCount > 0
        ? device.trackCount
        : _library.allTracks.where((t) => t.originDeviceId == device.id).length;
    return MusicLibrary(
      id: device.id,
      name: device.name,
      kind: device.kind,
      grant: device.grant,
      trackCount: count,
      link: linkFor(device.id),
      addedAt: device.pairedAt,
      lastConnectedAt: device.lastSeen,
      hidden: device.hidden,
    );
  }

  /// Hides a library's music, or puts it back.
  ///
  /// Cheap and instantly reversible: it writes one flag, re-derives the
  /// listings, and every song it took out of them is still on its machine and
  /// still on this device.
  Future<void> setLibraryHidden(String deviceId, bool hidden) async {
    final device = registeredDevice(deviceId);
    if (device == null || device.hidden == hidden) return;

    _table.setHidden(deviceId, hidden);
    _replaceDevice(device.copyWith(hidden: hidden));
    onLibraryVisibilityChanged?.call();
    notifyListeners();
  }

  /// Whether [track]'s music is being kept out of the lists by choice.
  bool isHiddenLibraryTrack(Track track) {
    final origin = track.originDeviceId;
    if (origin == null) return false;
    return registeredDevice(origin)?.hidden ?? false;
  }

  /// Whether [track] may be streamed from the library that holds it.
  bool _canStream(PairedDevice device) =>
      isReachable(device.id) && device.grant.allowsStreamingNow();

  /// The computer holding [track]'s audio, when this device still knows it.
  ///
  /// Falls back to [primaryDevice] for rows stamped with nothing — a library
  /// synced before tracks carried an origin, on a device whose migration
  /// found no paired computer to backfill from.
  PairedDevice? deviceForTrack(Track track) =>
      registeredDevice(track.originDeviceId) ??
      (track.originDeviceId == null ? _primary : null);

  /// Where [track] stands with a registered computer: here (never — a caller
  /// with a copy on this device should have checked
  /// [Track.isPlayableOffline] first), streamable, or out of reach.
  ///
  /// Device-only: a caller that also has plugin libraries of its own (only
  /// `MobileController` does, today) checks those first and falls back to
  /// this for anything else.
  TrackStanding standingFor(Track track) {
    if (track.isPlayableOffline) return TrackStanding.here;

    final device = deviceForTrack(track);
    if (device == null) {
      return const TrackStanding(TrackAvailability.unavailable);
    }
    return TrackStanding(
      _canStream(device)
          ? TrackAvailability.streamable
          : TrackAvailability.unavailable,
      deviceName: device.name,
    );
  }

  /// A streaming URL for [track], or null when nothing can serve it.
  Uri? streamUriFor(Track track) {
    final device = deviceForTrack(track);
    if (device == null || !_canStream(device)) return null;
    if (device.host == null || device.port == null) return null;
    return apiUri(
      device.baseUri(),
      ApiRoutes.trackAudio(track.id),
      token: device.token,
    );
  }

  /// Whether a copy of [track] may be taken onto this device, asked of the
  /// device holding it. Device-only — see [standingFor].
  bool canDownload(Track track) {
    if (track.isPlayableOffline) return false;
    final device = deviceForTrack(track);
    if (device == null) return false;
    return isReachable(device.id) && device.grant.allowsDownloadNow();
  }

  // ------------------------------------------------------------- what is shown

  /// Which half of the pair has to be updated before syncing can resume.
  Compatibility get updateNeeded => _updateNeeded;

  /// The primary computer's advertised version, when it has told us.
  String get serverVersion => _serverVersion;

  /// True from the moment Stop is pressed until the transfer has actually let
  /// go.
  bool get isStopping => _stopping;

  /// An earlier sync that did not finish, still holding its place in the
  /// queue.
  SyncRun? get pausedRun => _sync.isRunning ? null : _pausedRun;
  SyncRun? _pausedRun;

  void _reloadPausedRun() => _pausedRun = SyncRun.load(_db);

  /// How many songs an interrupted run still has to fetch.
  int get pausedRemaining => pausedRun?.remaining ?? 0;

  bool get autoSync => _db.getBoolSetting(SettingKeys.autoSync, fallback: true);

  void setAutoSync(bool value) {
    _db.setBoolSetting(SettingKeys.autoSync, value);
    notifyListeners();
  }

  /// Whether this device has been asked how it wants to sync.
  bool get hasChosenSyncSetup => _db.getBoolSetting(SettingKeys.syncSetupDone);

  void markSyncSetupDone() =>
      _db.setBoolSetting(SettingKeys.syncSetupDone, true);

  /// How much of each song this device asks for.
  SyncProfile get downloadProfile =>
      SyncProfile.fromId(_db.getSetting(SettingKeys.downloadProfile));

  /// Downloaded songs that came over at some other quality.
  List<Track> get atOtherQuality => _plan?.otherQuality ?? const [];

  /// Changes the quality future downloads arrive at.
  void setDownloadProfile(SyncProfile profile) {
    _db.setSetting(SettingKeys.downloadProfile, profile.id);
    final plan = _plan;
    if (plan != null) {
      _plan = SyncPlan(
        missing: plan.missing,
        orphaned: plan.orphaned,
        libraryVersion: plan.libraryVersion,
        otherQuality: SyncEngine.tracksAtOtherQuality(
          _library.allTracks,
          profile,
        ),
      );
    }
    notifyListeners();
  }

  /// Fetches everything already downloaded again, at the current quality.
  Future<void> redownloadAtCurrentQuality() async {
    final stale = atOtherQuality;
    if (stale.isEmpty) return;
    await downloadTracks(stale);
  }

  DateTime? get lastSyncAt {
    final raw = _db.getIntSetting(SettingKeys.lastSyncAt, fallback: 0);
    return raw == 0 ? null : DateTime.fromMillisecondsSinceEpoch(raw);
  }

  int get pendingCount => _plan?.missing.length ?? 0;

  LibraryClient? _clientFor(PairedDevice device) {
    if (device.host == null || device.port == null) return null;
    return LibraryClient(
      baseUri: device.baseUri(),
      token: device.token,
      deviceName: identity.name,
    );
  }

  // `identity` is a plain mutable field (declared above, with the other
  // constructor-provided state) rather than a private field behind a
  // getter/setter pair: a rename needs to replace it wholesale — see
  // `MobileController.rename` and `DesktopController.rename` — and there is
  // no extra behaviour on either side of reading or writing it.

  // ------------------------------------------------------------- lifecycle

  /// Reads the registry off disk, tokens and all.
  ///
  /// Also picks back up an interrupted run left over from last time, so a
  /// caller that reads [syncStatus] right after this returns already sees
  /// "431 of 700, paused" rather than an idle screen that suddenly turns into
  /// a running one a moment later.
  Future<void> loadDevices() async {
    final rows = _table.list();
    final revealed = <PairedDevice>[];
    for (final row in rows) {
      final device = await _secrets.reveal(row);
      if (device != null) revealed.add(device);
    }
    _devices = revealed;

    _primary =
        registeredDevice(_db.getSetting(SettingKeys.pairedServerId)) ??
        _devices.firstOrNull;
    if (_primary != null) {
      _db.setSetting(SettingKeys.pairedServerId, _primary!.id);
    }

    for (final device in _devices) {
      _links.putIfAbsent(device.id, () => LinkState.offline);
    }

    _reloadPausedRun();
    final interrupted = _pausedRun;
    if (interrupted != null) {
      _sync = SyncStatus(
        phase: SyncPhase.idle,
        completed: interrupted.completed,
        total: interrupted.total,
        failures: interrupted.failures,
        message:
            '${interrupted.remaining} '
            '${interrupted.remaining == 1 ? 'song' : 'songs'} left from the '
            'last sync.',
      );
    }
  }

  /// Locates the primary computer and confirms it still knows this device.
  Future<void> connect() async {
    final device = _primary;
    if (device == null) {
      notifyListeners();
      return;
    }
    await connectTo(device);
  }

  /// Checks on every registered computer, one after another.
  ///
  /// The primary computer goes first, because it is the one a screen is most
  /// likely to be waiting on.
  Future<void> connectAll() async {
    final ordered = <PairedDevice>[
      ?_primary,
      for (final device in _devices)
        if (device.id != _primary?.id) device,
    ];
    for (final device in ordered) {
      await connectTo(device);
    }
  }

  /// Finds one registered computer and confirms the pairing still stands.
  Future<void> connectTo(PairedDevice device) async {
    _links[device.id] = LinkState.searching;
    if (device.id == _primary?.id) _error = null;
    notifyListeners();

    // 1. Try the address we used last time — the common case.
    if (await _probe(device)) return;

    // 2. The computer may have a new IP; find it by device id over UDP.
    var found = await _discovery.findById(device.id);

    // 3. Broadcast can be blocked, so fall back to sweeping the subnet with
    //    plain requests.
    found ??= await _scanner.findById(
      device.id,
      ports: {device.port ?? kDefaultServerPort, kDefaultServerPort}.toList(),
    );

    if (found != null) {
      final updated = device.copyWith(
        host: found.host,
        port: found.port,
        name: found.status.deviceName,
      );
      await _remember(updated);
      _replaceDevice(updated);
      if (await _probe(updated)) return;
    }

    _setLink(device.id, LinkState.offline);
    _lastCheckedAt = DateTime.now();
    onLibraryVisibilityChanged?.call();
    notifyListeners();
  }

  void _setLink(String deviceId, LinkState state) {
    _links[deviceId] = state;
  }

  /// Puts an updated row back into the registry in place.
  void _replaceDevice(PairedDevice device) {
    _devices = [
      for (final existing in _devices)
        if (existing.id == device.id) device else existing,
    ];
    if (device.id == _primary?.id) _primary = device;
  }

  /// Writes the paired computer down, with its token kept wherever this
  /// platform keeps secrets.
  Future<void> _remember(PairedDevice device) async =>
      _table.upsert(await _secrets.protect(device));

  /// Asks one computer whether it is there and still knows this device.
  Future<bool> _probe(PairedDevice device) async {
    final client = _clientFor(device);
    if (client == null) return false;
    final isPrimary = device.id == _primary?.id;
    try {
      final status = await client.status();
      final verdict = checkCompatibility(
        peerProtocol: status.protocolVersion,
        peerMinProtocol: status.minClientProtocol,
      );

      if (!verdict.isOk) {
        final seen = device.copyWith(
          lastSeen: DateTime.now(),
          name: status.deviceName,
        );
        await _remember(seen);
        _replaceDevice(seen);
        if (isPrimary) {
          _serverVersion = status.appVersion;
          _updateNeeded = verdict;
          _error = _incompatibilityMessage(verdict, status);
        }
        _setLink(device.id, LinkState.incompatible);
        _lastCheckedAt = DateTime.now();
        onLibraryVisibilityChanged?.call();
        notifyListeners();
        return true;
      }

      await client.libraryVersion();
      final seen = device.copyWith(
        lastSeen: DateTime.now(),
        trackCount: status.trackCount,
      );
      await _remember(seen);
      _replaceDevice(seen);
      _protocols[device.id] = status.protocolVersion;
      if (isPrimary) {
        _updateNeeded = Compatibility.ok;
        _serverVersion = status.appVersion;
      }
      _setLink(device.id, LinkState.connected);
      _lastCheckedAt = DateTime.now();
      onLibraryVisibilityChanged?.call();
      notifyListeners();
      return true;
    } on LibraryClientException catch (error) {
      if (error.kind == ClientErrorKind.unauthorized && isPrimary) {
        _error = error.userMessage;
      }
      if (error.kind == ClientErrorKind.updateRequired) {
        if (isPrimary) {
          _error = error.userMessage;
          _updateNeeded = Compatibility.updateThisDevice;
        }
        _setLink(device.id, LinkState.incompatible);
        _lastCheckedAt = DateTime.now();
        onLibraryVisibilityChanged?.call();
        notifyListeners();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  String _incompatibilityMessage(Compatibility verdict, ServerStatus status) {
    final named = status.appVersion.isEmpty
        ? (status.deviceName.isEmpty ? 'that library' : status.deviceName)
        : '${status.deviceName} (version ${status.appVersion})';

    return switch (verdict) {
      Compatibility.updateThisDevice =>
        'This device is running Swayve $kAppVersion, which is too old for '
            '$named. Update the app here to connect again.',
      Compatibility.updatePeer =>
        'The Swayve app on $named is too old for this device. Update it '
            'there to connect again.',
      Compatibility.ok => '',
    };
  }

  // ---------------------------------------------------------------- pairing

  Future<bool> pairWith(PairingPayload payload) => _pair(
    host: payload.host,
    port: payload.port,
    code: payload.code,
    expectedId: payload.deviceId,
    name: payload.deviceName,
  );

  /// [host] may be a bare LAN address (`192.168.1.20`) or a full off-Wi‑Fi
  /// link pasted whole (`https://xyz.trycloudflare.com`) — [scheme] and
  /// [port] are read off the link by [DesktopConnectScreen] before this is
  /// called, since a relay address is TLS-only and carries no port of its
  /// own worth typing.
  Future<bool> pairManually({
    required String host,
    int? port,
    String scheme = 'http',
    required String code,
  }) => _pair(host: host, port: port, scheme: scheme, code: code);

  Future<bool> _pair({
    required String host,
    required int? port,
    String scheme = 'http',
    required String code,
    String? expectedId,
    String? name,
  }) async {
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final base = Uri(scheme: scheme, host: host, port: port);
      final result = await LibraryClient.pair(
        baseUri: base,
        code: code,
        deviceId: identity.id,
        deviceName: identity.name,
        platform: DeviceIdentity.currentPlatform(),
      );

      await _finishConnecting(
        result: result,
        host: host,
        port: base.port,
        scheme: scheme,
        expectedId: expectedId,
        name: name,
        kind: LibraryKind.myComputer,
      );
      _busy = false;
      notifyListeners();
      return true;
    } on LibraryClientException catch (error, stack) {
      Log.error(
        LogSubsystem.network,
        'Pairing rejected',
        data: {'kind': error.kind.name, 'status': ?error.status},
        error: error,
        stack: stack,
      );
      _error = error.userMessage;
      _busy = false;
      notifyListeners();
      return false;
    } catch (error, stack) {
      Log.error(
        LogSubsystem.network,
        'Pairing failed outside the client',
        error: error,
        stack: stack,
      );
      _error =
          "That computer couldn't be paired with. Check the code and "
          'try again.';
      _busy = false;
      notifyListeners();
      return false;
    }
  }

  // ----------------------------------------------------------------- invites

  Future<InvitePreview?> previewInvite(InvitePayload payload) async {
    _error = null;
    try {
      return await LibraryClient.previewInvite(
        baseUri: Uri(scheme: 'http', host: payload.host, port: payload.port),
        inviteId: payload.inviteId,
      );
    } on LibraryClientException catch (error) {
      final relay = payload.relayUrl;
      if (error.kind != ClientErrorKind.unreachable || relay == null) {
        _error = error.userMessage;
        notifyListeners();
        return null;
      }
      try {
        return await LibraryClient.previewInvite(
          baseUri: Uri.parse(relay),
          inviteId: payload.inviteId,
        );
      } on LibraryClientException catch (relayError) {
        _error = relayError.userMessage;
        notifyListeners();
        return null;
      }
    }
  }

  Future<bool> redeemInvite(InvitePayload payload) async {
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      ({String token, ServerStatus server, LibraryGrant grant}) result;
      try {
        result = await _redeemInviteOnce(payload, useRelay: false);
      } on LibraryClientException catch (error) {
        final relay = payload.relayUrl;
        if (error.kind != ClientErrorKind.unreachable || relay == null) rethrow;
        result = await _redeemInviteOnce(payload, useRelay: true);
      }

      await _finishConnecting(
        result: result,
        host: payload.host,
        port: payload.port,
        expectedId: payload.deviceId,
        name: payload.deviceName,
        kind: LibraryKind.sharedLibrary,
      );
      _busy = false;
      notifyListeners();
      return true;
    } on LibraryClientException catch (error, stack) {
      Log.error(
        LogSubsystem.network,
        'Invite refused',
        data: {'kind': error.kind.name, 'status': ?error.status},
        error: error,
        stack: stack,
      );
      _error = error.userMessage;
      _busy = false;
      notifyListeners();
      return false;
    } catch (error, stack) {
      Log.error(
        LogSubsystem.network,
        'Invite redemption failed outside the client',
        error: error,
        stack: stack,
      );
      _error = "That library couldn't be connected to. Try the invite again.";
      _busy = false;
      notifyListeners();
      return false;
    }
  }

  Future<({String token, ServerStatus server, LibraryGrant grant})>
  _redeemInviteOnce(InvitePayload payload, {required bool useRelay}) {
    final base = useRelay
        ? Uri.parse(payload.relayUrl!)
        : Uri(scheme: 'http', host: payload.host, port: payload.port);
    return LibraryClient.redeemInvite(
      baseUri: base,
      inviteId: payload.inviteId,
      deviceId: identity.id,
      deviceName: identity.name,
      platform: DeviceIdentity.currentPlatform(),
    );
  }

  /// The shared tail of every way this device ends up with a new library:
  /// writes the device, makes it the primary one, and updates what the rest
  /// of the app shows.
  Future<void> _finishConnecting({
    required ({String token, ServerStatus server, LibraryGrant grant}) result,
    required String host,
    required int port,
    String scheme = 'http',
    required String? expectedId,
    required String? name,
    required LibraryKind kind,
  }) async {
    final device = PairedDevice(
      id: expectedId ?? result.server.deviceId,
      name: name ?? result.server.deviceName,
      token: result.token,
      host: host,
      port: port,
      pairedAt: DateTime.now(),
      lastSeen: DateTime.now(),
      kind: kind,
      grant: result.grant,
      trackCount: result.server.trackCount,
      scheme: scheme,
    );

    await _remember(device);
    _devices = [
      device,
      for (final existing in _devices)
        if (existing.id != device.id) existing,
    ];
    _links[device.id] = LinkState.connected;

    _db.setSetting(SettingKeys.pairedServerId, device.id);
    _primary = device;
    onLibraryVisibilityChanged?.call();
  }

  /// Finds computers on this network, broadcasting first and sweeping the
  /// subnet only if that turns up nothing.
  ///
  /// Filtered against this device's own id: once a process can run both a
  /// [DiscoveryResponder] and a [DiscoveryClient] — which happens the moment
  /// a desktop also connects out to somebody else's library — a broadcast can
  /// come back answered by nobody but itself.
  Future<List<DiscoveredServer>> discoverComputers() async {
    final broadcast = _excludingSelf(
      await _discovery.find(timeout: const Duration(seconds: 2)),
    );
    if (broadcast.isNotEmpty) return broadcast;
    return _excludingSelf(await _scanner.scan());
  }

  List<DiscoveredServer> _excludingSelf(List<DiscoveredServer> servers) =>
      servers.where((server) => server.status.deviceId != identity.id).toList();

  /// Chooses which registered computer the sync controls act on.
  Future<void> setActiveDevice(String deviceId) async {
    final device = registeredDevice(deviceId);
    if (device == null || device.id == _primary?.id) return;

    _primary = device;
    _plan = null;
    _updateNeeded = Compatibility.ok;
    _serverVersion = '';
    _error = null;
    _db.setSetting(SettingKeys.pairedServerId, device.id);
    notifyListeners();

    if (!isReachable(device.id)) await connectTo(device);
  }

  /// Forgets one registered computer.
  Future<void> unpairDevice(String deviceId) async {
    _table.delete(deviceId);
    await _secrets.forget(deviceId);
    _devices = [
      for (final device in _devices)
        if (device.id != deviceId) device,
    ];
    _links.remove(deviceId);
    _protocols.remove(deviceId);

    if (_primary?.id == deviceId) {
      _primary = _devices.firstOrNull;
      _plan = null;
      _updateNeeded = Compatibility.ok;
      _serverVersion = '';
      if (_primary == null) {
        _db.deleteSetting(SettingKeys.pairedServerId);
      } else {
        _db.setSetting(SettingKeys.pairedServerId, _primary!.id);
      }
    }

    onLibraryVisibilityChanged?.call();
    notifyListeners();
  }

  /// Forgets the primary computer.
  Future<void> unpair() async {
    final device = _primary;
    if (device == null) return;
    await unpairDevice(device.id);
  }

  // ------------------------------------------------------------------ likes

  bool _flushingLikes = false;

  /// How many likes this device is still holding on a computer's behalf.
  int get undeliveredLikes => LikeOutbox.load(_db).length;

  /// Called the moment a like has been stored on this device.
  void publishLike(Track track, bool liked) {
    LikeOutbox.load(_db)
      ..record(
        PendingLike(
          trackId: track.id,
          hash: track.hash,
          liked: liked,
          at: track.likedAt ?? DateTime.now(),
        ),
      )
      ..save(_db);
    unawaited(flushLikes());
  }

  /// The library that should be told about a like, when there is one.
  PairedDevice? _likeDestination(PendingLike like) {
    final track = _library.trackById(like.trackId);
    final device = track == null ? null : deviceForTrack(track);
    if (device == null || !isReachable(device.id)) return null;

    if ((_protocols[device.id] ?? 1) < kLikesProtocol) return null;
    return device;
  }

  /// Delivers whatever likes are owed, and keeps whatever cannot be
  /// delivered.
  Future<void> flushLikes() async {
    if (_flushingLikes) return;
    if (_devices.isEmpty) return;
    if (LikeOutbox.load(_db).isEmpty) return;

    _flushingLikes = true;
    final clients = <String, LibraryClient>{};
    try {
      while (true) {
        final owed = LikeOutbox.load(_db).entries;
        if (owed.isEmpty) return;

        var delivered = false;

        for (final like in owed) {
          final device = _likeDestination(like);
          if (device == null) continue;

          final client = clients[device.id] ??=
              _clientFor(device) ?? _nullClient;
          if (identical(client, _nullClient)) continue;

          try {
            await client.setLiked(
              trackId: like.trackId,
              hash: like.hash,
              liked: like.liked,
              likedAt: like.at,
            );
          } on LibraryClientException {
            clients[device.id] = _nullClient;
            continue;
          }

          delivered = true;

          final current = LikeOutbox.load(_db);
          if (current.holds(like)) {
            current
              ..forget(like.hash)
              ..save(_db);
          }
        }

        if (!delivered) return;
      }
    } finally {
      _flushingLikes = false;
      for (final client in clients.values) {
        if (!identical(client, _nullClient)) client.close();
      }
    }
  }

  static final LibraryClient _nullClient = LibraryClient(
    baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: 1),
    token: '',
  );

  // ------------------------------------------------------------------- sync

  /// Asks every connected computer what's changed and, optionally, starts
  /// pulling it.
  Future<void> refresh({bool autoDownload = false}) async {
    if (_devices.isEmpty) return;

    await connectAll();
    final reachable = _devices
        .where((device) => isReachable(device.id))
        .toList();
    if (reachable.isEmpty) return;

    _engine.beginRun();
    _stopping = false;

    _busy = true;
    _sync = _sync.copyWith(phase: SyncPhase.checking, clearMessage: true);
    _error = null;
    notifyListeners();

    final missing = <Track>[];
    final orphaned = <Track>[];
    var activeVersion = 0;

    try {
      await flushLikes();

      for (final device in reachable) {
        final client = _clientFor(device);
        if (client == null) continue;
        try {
          final plan = await _engine.refreshMetadata(
            client,
            profile: downloadProfile,
            deviceId: device.id,
            pruneArtistProfiles: _devices.length == 1,
          );
          if (device.id == _primary?.id) activeVersion = plan.libraryVersion;
          orphaned.addAll(plan.orphaned);
        } finally {
          client.close();
        }
      }

      missing.addAll(
        _library.syncableTracks.where(
          (t) => t.syncState != SyncState.downloaded,
        ),
      );
      missing.sort((a, b) {
        final byAlbum = a.albumKey.compareTo(b.albumKey);
        if (byAlbum != 0) return byAlbum;
        return (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0);
      });

      _plan = SyncPlan(
        missing: missing,
        orphaned: orphaned,
        libraryVersion: activeVersion,
        otherQuality: SyncEngine.tracksAtOtherQuality(
          _library.allTracks,
          downloadProfile,
        ),
      );
      _lastCheckedAt = DateTime.now();
      _sync = SyncStatus(phase: SyncPhase.idle, total: missing.length);
      onLibraryVisibilityChanged?.call();
      notifyListeners();

      if (autoDownload && missing.isNotEmpty) {
        await _downloadAcross(missing);
        return;
      }
    } on LibraryClientException catch (error, stack) {
      Log.error(
        LogSubsystem.sync,
        'Library read refused',
        data: {'kind': error.kind.name, 'status': ?error.status},
        error: error,
        stack: stack,
      );
      _error = error.userMessage;
      _sync = SyncStatus(phase: SyncPhase.failed, message: error.userMessage);
    } catch (error, stack) {
      Log.error(
        LogSubsystem.sync,
        'Library read failed outside the client',
        error: error,
        stack: stack,
      );
      _error =
          "That library's music list couldn't be read. Try again in a "
          'moment.';
      _sync = SyncStatus(phase: SyncPhase.failed, message: _error);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Downloads everything currently missing.
  Future<void> syncAll() async {
    if (pausedRun != null) {
      await resumeSync();
      return;
    }

    final missing = _plan?.missing ?? const <Track>[];
    if (missing.isEmpty) {
      await refresh(autoDownload: true);
      return;
    }
    await downloadTracks(missing);
  }

  /// Downloads a specific selection of computer-held songs — one song, or a
  /// whole album.
  ///
  /// Device-targeted only. A caller with plugin libraries of its own (only
  /// `MobileController`, today) partitions those out first and hands the
  /// rest here.
  Future<void> downloadTracks(List<Track> tracks) async {
    if (tracks.isEmpty || _devices.isEmpty) return;
    _engine.beginRun();
    _stopping = false;
    await _downloadAcross(tracks);
  }

  /// Fetches [tracks] from whichever computers hold them.
  Future<void> _downloadAcross(
    List<Track> tracks, {
    int completedBefore = 0,
    int failuresBefore = 0,
    int? runTotal,
  }) async {
    await connectAll();

    final byDevice = <String, List<Track>>{};
    final unreachable = <Track>[];
    for (final track in tracks) {
      final device = deviceForTrack(track);
      if (device == null || !isReachable(device.id)) {
        unreachable.add(track);
        continue;
      }
      byDevice.putIfAbsent(device.id, () => <Track>[]).add(track);
    }

    if (byDevice.isEmpty) {
      _error = link == LinkState.incompatible
          ? _error
          : unreachable.length == tracks.length && tracks.length > 1
          ? 'None of these songs can be downloaded right now — the '
                'libraries holding them are not connected.'
          : "Can't reach the library holding this music right now.";
      notifyListeners();
      return;
    }

    final passes = byDevice.entries.toList();
    var completed = completedBefore;
    var failures = failuresBefore;
    final wholeRun = {for (final track in tracks) track.id};
    final attempted = passes.fold(0, (sum, e) => sum + e.value.length);
    final total = runTotal ?? (completedBefore + attempted);

    for (var i = 0; i < passes.length; i++) {
      if (_engine.isCancelled) break;
      final device = registeredDevice(passes[i].key);
      if (device == null) continue;
      final client = _clientFor(device);
      if (client == null) continue;

      final status = await _runDownload(
        client,
        passes[i].value,
        closeClient: true,
        completedBefore: completed,
        failuresBefore: failures,
        runTotal: total,
        tail: [
          for (var j = i + 1; j < passes.length; j++)
            for (final track in passes[j].value) track.id,
        ],
        alsoKeep: wholeRun,
      );
      if (status == null) return;
      completed = status.completed;
      failures = status.failures;
      if (status.phase == SyncPhase.failed || status.phase == SyncPhase.idle) {
        return;
      }
    }
  }

  /// Runs one computer's share of a transfer.
  Future<SyncStatus?> _runDownload(
    LibraryClient client,
    List<Track> tracks, {
    required bool closeClient,
    int completedBefore = 0,
    int failuresBefore = 0,
    int? runTotal,
    List<String> tail = const [],
    Set<String> alsoKeep = const {},
  }) async {
    if (_engine.isCancelled) {
      _stopping = false;
      notifyListeners();
      return null;
    }

    _busy = true;
    notifyListeners();
    try {
      if (!await _makeRoomFor(tracks, alsoKeep: alsoKeep)) {
        return null;
      }

      final status = await _engine.download(
        client: client,
        tracks: tracks,
        profile: downloadProfile,
        completedBefore: completedBefore,
        failuresBefore: failuresBefore,
        runTotal: runTotal,
        tail: tail,
        onStatus: (status) {
          _sync = status;
          notifyListeners();
        },
      );
      _plan = SyncPlan(
        missing: _library.syncableTracks
            .where((t) => t.syncState != SyncState.downloaded)
            .toList(),
        orphaned: _plan?.orphaned ?? const [],
        libraryVersion: _plan?.libraryVersion ?? 0,
        otherQuality: SyncEngine.tracksAtOtherQuality(
          _library.allTracks,
          downloadProfile,
        ),
      );
      onLibraryVisibilityChanged?.call();
      return status;
    } finally {
      _busy = false;
      _stopping = false;
      _reloadPausedRun();
      if (closeClient) client.close();
      notifyListeners();
    }
  }

  /// Clears space for [tracks] if the storage budget requires it. Always
  /// true when there is no [StorageManager] — desktop's default, unlimited.
  Future<bool> _makeRoomFor(
    List<Track> tracks, {
    Set<String> alsoKeep = const {},
  }) async {
    final storage = _storage;
    if (storage == null) return true;
    final budget = storage.budget;
    if (budget == null) return true;

    final profile = downloadProfile;
    final incoming = tracks.fold<int>(
      0,
      (total, track) =>
          total +
          profile.estimateBytes(
            source: track.spec,
            duration: track.duration,
            sourceBytes: track.fileSize,
          ),
    );

    final keep = {for (final track in tracks) track.id, ...alsoKeep};
    final plan = storage.planEviction(incomingBytes: incoming, keep: keep);
    if (plan.isEmpty) return true;

    if (!storage.autoFree) {
      _sync = SyncStatus(
        phase: SyncPhase.failed,
        message:
            'This would go over your storage limit. Raise the limit, or '
            'turn on making room automatically, or remove some downloads '
            'first.',
      );
      _error = _sync.message;
      return false;
    }

    await storage.apply(plan);
    notifyListeners();
    return true;
  }

  /// Stops the run. Takes effect inside the current transfer, not after it.
  void cancelSync() {
    if (!_sync.isRunning) return;
    _stopping = true;
    _engine.cancel();
    notifyListeners();
  }

  /// Cancels the run without marking it a user-initiated stop.
  ///
  /// What a caller reaches for when the *process* is about to be suspended —
  /// backgrounded on a phone — rather than someone pressing Stop. [isStopping]
  /// stays false, so the interface does not say "Stopping…" for a pause
  /// nobody asked for.
  void cancelSilently() {
    if (!_sync.isRunning) return;
    _engine.cancel();
    notifyListeners();
  }

  /// Throws away an interrupted run without continuing it.
  void forgetPausedRun() {
    SyncRun.clear(_db);
    _pausedRun = null;
    _sync = const SyncStatus();
    notifyListeners();
  }

  /// Continues an interrupted run from where it stopped.
  Future<void> resumeSync() async {
    if (_sync.isRunning) return;

    _reloadPausedRun();
    final run = _pausedRun;
    if (run == null || _devices.isEmpty) return;

    final byId = {for (final track in _library.allTracks) track.id: track};
    final queue = <Track>[
      for (final id in run.pending)
        if (byId[id] case final track?)
          if (track.syncState != SyncState.downloaded) track,
    ];

    if (queue.isEmpty) {
      SyncRun.clear(_db);
      _pausedRun = null;
      _sync = const SyncStatus();
      notifyListeners();
      await refresh();
      return;
    }

    _engine.beginRun();
    _stopping = false;
    await _downloadAcross(
      queue,
      completedBefore: run.completed,
      failuresBefore: run.failures,
      runTotal: run.total,
    );
  }

  /// Retries songs whose last transfer failed.
  Future<void> retryFailed() async {
    final failed = _library.allTracks
        .where((t) => t.syncState == SyncState.failed)
        .toList();
    if (failed.isEmpty) return;
    await downloadTracks(failed);
  }

  Future<int> freeUpOrphaned() async {
    final orphaned = _plan?.orphaned ?? const <Track>[];
    if (orphaned.isEmpty) return 0;
    final freed = await _engine.removeDownloads(orphaned, deleteRows: true);
    _plan = SyncPlan(
      missing: _plan?.missing ?? const [],
      orphaned: const [],
      libraryVersion: _plan?.libraryVersion ?? 0,
    );
    notifyListeners();
    return freed;
  }

  /// Deletes every downloaded file this device holds.
  Future<int> removeAllDownloads() async {
    final downloaded = _library.downloadedTracks;
    if (downloaded.isEmpty) return 0;
    final freed = await _engine.removeDownloads(downloaded);
    await _refreshPlan();
    notifyListeners();
    return freed;
  }

  Future<void> _refreshPlan() async {
    _plan = SyncPlan(
      missing: _library.syncableTracks
          .where((t) => t.syncState != SyncState.downloaded)
          .toList(),
      orphaned: _plan?.orphaned ?? const [],
      libraryVersion: _plan?.libraryVersion ?? 0,
      otherQuality: SyncEngine.tracksAtOtherQuality(
        _library.allTracks,
        downloadProfile,
      ),
    );
  }

  /// Deletes the audio for [tracks] and answers with the bytes reclaimed.
  Future<int> removeDownloads(List<Track> tracks) async {
    final held = tracks
        .where((t) => t.syncState == SyncState.downloaded)
        .toList();
    if (held.isEmpty) return 0;
    final freed = await _engine.removeDownloads(held);
    await _refreshPlan();
    notifyListeners();
    return freed;
  }

  /// Everything downloaded from one library.
  List<Track> downloadsFrom(String libraryId) {
    if (libraryId == MusicLibrary.thisDeviceId) {
      return _library.downloadedTracks;
    }
    return _library.downloadedTracks
        .where((t) => t.originDeviceId == libraryId)
        .toList();
  }

  /// Whether deleting [track]'s audio would be hard to undo.
  bool isStranded(Track track) {
    if (track.syncState != SyncState.downloaded) return false;
    final device = deviceForTrack(track);
    if (device == null) return true;
    return !isReachable(device.id) || !device.grant.allowsDownloadNow();
  }

  /// How many of [tracks] could not be fetched back after being deleted.
  int strandedBy(List<Track> tracks) => tracks.where(isStranded).length;

  /// The bytes [tracks] are holding on this device.
  int heldBytes(List<Track> tracks) => tracks
      .where((t) => t.syncState == SyncState.downloaded)
      .fold(0, (total, t) => total + t.heldSize);

  void clearError() {
    _error = null;
    notifyListeners();
  }

  /// Convenience for the "download this album" button.
  List<Track> undownloaded(Iterable<Track> tracks) =>
      tracks.where((t) => t.syncState != SyncState.downloaded).toList();

  /// Removes the least recently played downloads until the library fits the
  /// budget again. A no-op with no [StorageManager]. Returns the bytes
  /// recovered.
  Future<int> freeUpSpace() async {
    final storage = _storage;
    if (storage == null) return 0;
    final plan = storage.planEviction();
    if (plan.isEmpty) return 0;
    final freed = await storage.apply(plan);
    notifyListeners();
    return freed;
  }

  void setStorageBudget(int? bytes) {
    final storage = _storage;
    if (storage == null) return;
    storage.budget = bytes;
    notifyListeners();
  }

  void setAutoFreeSpace(bool value) {
    final storage = _storage;
    if (storage == null) return;
    storage.autoFree = value;
    notifyListeners();
  }
}

/// One direction's worth of "computers this device is registered with" —
/// either `devices` or `remote_computers` — bundled so the rest of this file
/// can read and write the registry without caring which table it lives in.
class _DeviceTable {
  const _DeviceTable({
    required this.list,
    required this.upsert,
    required this.delete,
    required this.setHidden,
  });

  factory _DeviceTable.devices(AppDatabase db) => _DeviceTable(
    list: db.devices,
    upsert: db.upsertDevice,
    delete: db.deleteDevice,
    setHidden: db.setDeviceHidden,
  );

  factory _DeviceTable.remoteComputers(AppDatabase db) => _DeviceTable(
    list: db.remoteComputers,
    upsert: db.upsertRemoteComputer,
    delete: db.deleteRemoteComputer,
    setHidden: db.setRemoteComputerHidden,
  );

  final List<PairedDevice> Function() list;
  final void Function(PairedDevice) upsert;
  final void Function(String id) delete;
  final void Function(String id, bool hidden) setHidden;
}
