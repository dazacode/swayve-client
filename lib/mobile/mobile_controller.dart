import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_info.dart';
import '../core/database/app_database.dart';
import '../core/models/device.dart';
import '../core/models/sync_status.dart';
import '../core/models/track.dart';
import '../core/networking/discovery.dart';
import '../core/networking/protocol.dart';
import '../core/networking/subnet_scanner.dart';
import '../core/services/app_paths.dart';
import '../core/services/device_identity.dart';
import '../core/services/library_store.dart';
import 'connection/library_client.dart';
import 'sync/sync_engine.dart';

/// Drives the phone side: staying paired, noticing new music, and pulling it
/// down.
///
/// Everything here is best-effort. The library and player must keep working
/// with no computer in sight, so connection failures only ever change a status
/// banner — never the ability to play what's already downloaded.
class MobileController extends ChangeNotifier {
  MobileController({
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    required DeviceIdentity identity,
  })  : _db = database,
        _library = library,
        _identity = identity,
        _engine = SyncEngine(database: database, library: library, paths: paths);

  final AppDatabase _db;
  final LibraryStore _library;
  final DeviceIdentity _identity;
  final SyncEngine _engine;

  static const _discovery = DiscoveryClient();
  static const _scanner = SubnetScanner();

  PairedDevice? _server;
  LinkState _link = LinkState.unpaired;
  SyncStatus _sync = const SyncStatus();
  SyncPlan? _plan;
  String? _error;
  bool _busy = false;
  DateTime? _lastCheckedAt;
  Compatibility _updateNeeded = Compatibility.ok;
  String _serverVersion = '';

  // ------------------------------------------------------------------ state

  PairedDevice? get server => _server;
  LinkState get link => _link;
  SyncStatus get syncStatus => _sync;
  SyncPlan? get plan => _plan;
  String? get error => _error;
  bool get isBusy => _busy;
  bool get isPaired => _server != null;
  DateTime? get lastCheckedAt => _lastCheckedAt;

  /// Which half of the pair has to be updated before syncing can resume.
  Compatibility get updateNeeded => _updateNeeded;

  /// The desktop's advertised version, when it has told us.
  String get serverVersion => _serverVersion;

  bool get autoSync => _db.getBoolSetting(SettingKeys.autoSync, fallback: true);

  DateTime? get lastSyncAt {
    final raw = _db.getIntSetting(SettingKeys.lastSyncAt, fallback: 0);
    return raw == 0 ? null : DateTime.fromMillisecondsSinceEpoch(raw);
  }

  int get pendingCount => _plan?.missing.length ?? 0;

  LibraryClient? _clientFor(PairedDevice device) {
    if (device.host == null || device.port == null) return null;
    return LibraryClient(baseUri: device.baseUri(), token: device.token);
  }

  // ------------------------------------------------------------- lifecycle

  Future<void> init() async {
    _library.reload();
    _server = _db.devices().firstOrNull;
    _link = _server == null ? LinkState.unpaired : LinkState.offline;
    notifyListeners();

    if (_server != null) {
      await connect();
      if (_link == LinkState.connected) {
        await refresh(autoDownload: autoSync);
      }
    }
  }

  /// Locates the paired computer and confirms it still knows this phone.
  Future<void> connect() async {
    final device = _server;
    if (device == null) {
      _link = LinkState.unpaired;
      notifyListeners();
      return;
    }

    _link = LinkState.searching;
    _error = null;
    notifyListeners();

    // 1. Try the address we used last time — the common case.
    if (await _probe(device)) return;

    // 2. The computer may have a new IP; find it by device id over UDP.
    var found = await _discovery.findById(device.id);

    // 3. Broadcast can be blocked (notably on iOS without Apple's multicast
    //    entitlement), so fall back to sweeping the subnet with plain requests.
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
      _db.upsertDevice(updated);
      _server = updated;
      if (await _probe(updated)) return;
    }

    _link = LinkState.offline;
    _lastCheckedAt = DateTime.now();
    notifyListeners();
  }

  Future<bool> _probe(PairedDevice device) async {
    final client = _clientFor(device);
    if (client == null) return false;
    try {
      // `status` is unauthenticated and is never version-gated, so it answers
      // even when the two builds can't work together — which is how we find
      // that out before anything else fails.
      final status = await client.status();
      final verdict = checkCompatibility(
        peerProtocol: status.protocolVersion,
        peerMinProtocol: status.minClientProtocol,
      );

      if (!verdict.isOk) {
        _server = device.copyWith(
          lastSeen: DateTime.now(),
          name: status.deviceName,
        );
        _db.upsertDevice(_server!);
        _serverVersion = status.appVersion;
        _updateNeeded = verdict;
        _error = _incompatibilityMessage(verdict, status);
        _link = LinkState.incompatible;
        _lastCheckedAt = DateTime.now();
        notifyListeners();
        // Reachable and identified, so stop hunting for it on the network.
        return true;
      }

      // `libraryVersion` proves the pairing is still valid, which is what
      // actually matters before syncing.
      await client.libraryVersion();
      _server = device.copyWith(lastSeen: DateTime.now());
      _db.upsertDevice(_server!);
      _updateNeeded = Compatibility.ok;
      _serverVersion = status.appVersion;
      _link = LinkState.connected;
      _lastCheckedAt = DateTime.now();
      notifyListeners();
      return true;
    } on LibraryClientException catch (error) {
      if (error.kind == ClientErrorKind.unauthorized) {
        _error = error.userMessage;
      }
      // A desktop new enough to gate but old enough not to advertise it will
      // answer 426 here rather than failing the status check.
      if (error.kind == ClientErrorKind.updateRequired) {
        _error = error.userMessage;
        _updateNeeded = Compatibility.updateThisDevice;
        _link = LinkState.incompatible;
        _lastCheckedAt = DateTime.now();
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
        ? 'your computer'
        : '${status.deviceName} (version ${status.appVersion})';

    return switch (verdict) {
      Compatibility.updateThisDevice =>
        'This phone is running Music Sync $kAppVersion, which is too old for '
            '$named. Update the app on this phone to start syncing again.',
      Compatibility.updatePeer =>
        'The Music Sync app on $named is too old for this phone. Update it on '
            'your computer to start syncing again.',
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

  Future<bool> pairManually({
    required String host,
    required int port,
    required String code,
  }) =>
      _pair(host: host, port: port, code: code);

  Future<bool> _pair({
    required String host,
    required int port,
    required String code,
    String? expectedId,
    String? name,
  }) async {
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final base = Uri(scheme: 'http', host: host, port: port);
      final result = await LibraryClient.pair(
        baseUri: base,
        code: code,
        deviceId: _identity.id,
        deviceName: _identity.name,
      );

      final device = PairedDevice(
        id: expectedId ?? result.server.deviceId,
        name: name ?? result.server.deviceName,
        token: result.token,
        host: host,
        port: port,
        pairedAt: DateTime.now(),
        lastSeen: DateTime.now(),
      );

      // Only one computer at a time in the MVP.
      for (final existing in _db.devices()) {
        _db.deleteDevice(existing.id);
      }
      _db.upsertDevice(device);
      _db.setSetting(SettingKeys.pairedServerId, device.id);

      _server = device;
      _link = LinkState.connected;
      _busy = false;
      notifyListeners();

      await refresh(autoDownload: autoSync);
      return true;
    } on LibraryClientException catch (error) {
      _error = error.userMessage;
      _busy = false;
      notifyListeners();
      return false;
    } catch (error) {
      _error = 'Pairing failed: $error';
      _busy = false;
      notifyListeners();
      return false;
    }
  }

  /// Finds computers on this network, broadcasting first and sweeping the
  /// subnet only if that turns up nothing.
  Future<List<DiscoveredServer>> discoverComputers() async {
    final broadcast = await _discovery.find(timeout: const Duration(seconds: 2));
    if (broadcast.isNotEmpty) return broadcast;
    return _scanner.scan();
  }

  Future<void> unpair() async {
    final device = _server;
    if (device != null) _db.deleteDevice(device.id);
    _db.deleteSetting(SettingKeys.pairedServerId);
    _server = null;
    _plan = null;
    _link = LinkState.unpaired;
    notifyListeners();
  }

  // ------------------------------------------------------------------- sync

  /// Asks the computer what's changed and, optionally, starts pulling it.
  Future<void> refresh({bool autoDownload = false}) async {
    final device = _server;
    if (device == null) return;
    if (_link != LinkState.connected) {
      await connect();
      if (_link != LinkState.connected) return;
    }

    final client = _clientFor(device);
    if (client == null) return;

    _busy = true;
    _sync = _sync.copyWith(phase: SyncPhase.checking, clearMessage: true);
    _error = null;
    notifyListeners();

    try {
      _plan = await _engine.refreshMetadata(client);
      _lastCheckedAt = DateTime.now();
      _sync = SyncStatus(
        phase: SyncPhase.idle,
        total: _plan!.missing.length,
      );
      notifyListeners();

      if (autoDownload && _plan!.missing.isNotEmpty) {
        await _runDownload(client, _plan!.missing, closeClient: true);
        return;
      }
    } on LibraryClientException catch (error) {
      _error = error.userMessage;
      _link = error.kind == ClientErrorKind.unauthorized
          ? LinkState.offline
          : LinkState.offline;
      _sync = SyncStatus(phase: SyncPhase.failed, message: error.userMessage);
    } catch (error) {
      _error = 'Could not read the library: $error';
      _sync = SyncStatus(phase: SyncPhase.failed, message: _error);
    } finally {
      _busy = false;
      client.close();
      notifyListeners();
    }
  }

  /// Downloads everything currently missing.
  Future<void> syncAll() async {
    final missing = _plan?.missing ?? const <Track>[];
    if (missing.isEmpty) {
      await refresh(autoDownload: true);
      return;
    }
    await downloadTracks(missing);
  }

  /// Downloads a specific selection — one song, or a whole album.
  Future<void> downloadTracks(List<Track> tracks) async {
    final device = _server;
    if (device == null || tracks.isEmpty) return;

    if (_link != LinkState.connected) {
      await connect();
      if (_link != LinkState.connected) {
        // Keep the version explanation if that's why we can't sync; replacing
        // it with "can't reach your computer" would send someone hunting for
        // a network fault that isn't there.
        if (_link != LinkState.incompatible) {
          _error = "Can't reach your computer right now.";
        }
        notifyListeners();
        return;
      }
    }

    final client = _clientFor(device);
    if (client == null) return;
    await _runDownload(client, tracks, closeClient: true);
  }

  Future<void> _runDownload(
    LibraryClient client,
    List<Track> tracks, {
    required bool closeClient,
  }) async {
    _busy = true;
    notifyListeners();
    try {
      await _engine.download(
        client: client,
        tracks: tracks,
        onStatus: (status) {
          _sync = status;
          notifyListeners();
        },
      );
      // Recompute what's left so the badge and the sync screen agree.
      _plan = SyncPlan(
        missing: _library.tracks
            .where((t) => t.syncState != SyncState.downloaded)
            .toList(),
        orphaned: _plan?.orphaned ?? const [],
        libraryVersion: _plan?.libraryVersion ?? 0,
      );
    } finally {
      _busy = false;
      if (closeClient) client.close();
      notifyListeners();
    }
  }

  void cancelSync() {
    _engine.cancel();
    notifyListeners();
  }

  /// Retries songs whose last transfer failed.
  Future<void> retryFailed() async {
    final failed =
        _library.tracks.where((t) => t.syncState == SyncState.failed).toList();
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

  Future<void> removeDownload(Track track) async {
    await _engine.removeDownloads([track]);
    notifyListeners();
  }

  void setAutoSync(bool value) {
    _db.setBoolSetting(SettingKeys.autoSync, value);
    notifyListeners();
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  /// Convenience for the "download this album" button.
  List<Track> undownloaded(Iterable<Track> tracks) =>
      tracks.where((t) => t.syncState != SyncState.downloaded).toList();

  /// The port the phone should assume when a user types only an IP address.
  static int get defaultPort => kDefaultServerPort;
}
