import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

import '../core/app_info.dart';
import '../core/database/app_database.dart';
import '../core/models/device.dart';
import '../core/networking/discovery.dart';
import '../core/networking/network_info.dart';
import '../core/networking/protocol.dart';
import '../core/services/app_paths.dart';
import '../core/services/device_identity.dart';
import '../core/services/library_store.dart';
import 'scanner/library_scanner.dart';
import 'server/library_server.dart';
import 'server/pairing_manager.dart';
import 'transcode/transcode_service.dart';
import 'watcher/folder_watcher.dart';

/// Drives everything the computer is responsible for: owning the music folder,
/// keeping the index current, and serving it to paired phones.
class DesktopController extends ChangeNotifier {
  DesktopController({
    required AppDatabase database,
    required LibraryStore library,
    required DeviceIdentity identity,
    required AppPaths paths,
  })  : _db = database,
        _library = library,
        _identity = identity {
    _pairing = PairingManager(_db);
    transcoder = TranscodeService(
      cacheDir: paths.transcodeDir,
      cacheLimitBytes: _db.getIntSetting(
        SettingKeys.transcodeCacheLimitBytes,
        fallback: 8 * 1024 * 1024 * 1024,
      ),
    );
    // The transcoder is its own notifier, and settings watches this one.
    // Forwarding means "converting 3 songs" updates on screen without the UI
    // having to know that two objects are involved.
    transcoder.addListener(notifyListeners);
    _server = LibraryServer(
      database: _db,
      pairing: _pairing,
      statusProvider: _currentStatus,
      transcoder: transcoder,
      onLikeChanged: _handleRemoteLike,
    );
    _discovery = DiscoveryResponder(statusProvider: _currentStatus);
    _watcher = FolderWatcher(
      onChanged: () => rescan(reason: ScanReason.watcher),
      onError: (error) => _setWarning(_describe(error)),
    );
    // A heart pressed on this computer has to reach the phones as surely as
    // one pressed on a phone reaches this computer. Nothing pushes; phones
    // come and look when the library version moves, so moving it is the whole
    // of "telling them".
    _library.likeSink = (_, _) {
      _bumpLibraryVersion();
      notifyListeners();
    };
  }

  final AppDatabase _db;
  final LibraryStore _library;
  DeviceIdentity _identity;

  late final PairingManager _pairing;
  late final LibraryServer _server;

  /// Makes the smaller copies phones ask for. Public because the settings
  /// screen reports on it directly — whether an encoder was found, how much
  /// the cache is holding — and routing that through a dozen getters here
  /// would only obscure where the state actually lives.
  late final TranscodeService transcoder;
  late final DiscoveryResponder _discovery;
  late final FolderWatcher _watcher;

  static const _scanner = LibraryScanner();

  String? _musicFolder;
  bool _isScanning = false;
  ScanProgress? _scanProgress;
  Timer? _progressTicker;
  bool _progressPending = false;

  /// Set when a rescan is asked for while one is already running.
  bool _rescanAgain = false;
  bool _rescanAgainForce = false;
  ScanReason _scanReason = ScanReason.manual;
  List<ScanIssue> _issues = const [];
  DateTime? _lastScanAt;

  int? _serverPort;
  String? _serverError;
  String? _warning;
  List<String> _addresses = const [];
  PairingSession? _pairingSession;
  Timer? _pairingTicker;

  // ------------------------------------------------------------------ state

  String? get musicFolder => _musicFolder;
  bool get hasFolder => _musicFolder != null;
  bool get isScanning => _isScanning;
  ScanProgress? get scanProgress => _scanProgress;
  ScanReason get scanReason => _scanReason;
  List<ScanIssue> get issues => _issues;
  DateTime? get lastScanAt => _lastScanAt;

  bool get isServerRunning => _server.isRunning;
  int? get serverPort => _serverPort;
  String? get serverError => _serverError;
  String? get warning => _warning;
  List<String> get addresses => _addresses;
  String? get primaryAddress => _addresses.isEmpty ? null : _addresses.first;

  DeviceIdentity get identity => _identity;
  int get libraryVersion => _db.getIntSetting(SettingKeys.libraryVersion);
  List<PairedDevice> get pairedDevices => _pairing.pairedDevices();
  PairingSession? get pairingSession => _pairingSession;
  bool get isWatching => _watcher.isWatching;

  /// The QR payload for the current pairing window, or null when no window is
  /// open (or the server isn't reachable yet).
  PairingPayload? get pairingPayload {
    final session = _pairingSession;
    final host = primaryAddress;
    final port = _serverPort;
    if (session == null || session.isExpired || host == null || port == null) {
      return null;
    }
    return PairingPayload(
      deviceId: _identity.id,
      deviceName: _identity.name,
      host: host,
      port: port,
      code: session.code,
    );
  }

  ServerStatus _currentStatus() => ServerStatus(
        deviceId: _identity.id,
        deviceName: _identity.name,
        libraryVersion: libraryVersion,
        trackCount: _db.trackCount(),
        protocolVersion: kProtocolVersion,
        minClientProtocol: kMinCompatibleProtocol,
        appVersion: kAppVersion,
        // Advertise the address we believe phones should use, so a discovery
        // reply that leaves via some other adapter still points them here.
        host: primaryAddress,
        port: _serverPort,
      );

  // ------------------------------------------------------------- lifecycle

  Future<void> init() async {
    _musicFolder = _db.getSetting(SettingKeys.musicFolder);
    _library.reload();
    notifyListeners();

    // Finding the encoder means running it, which is fast but not instant.
    // Nothing above waits on it: a phone that connects in the first second
    // gets original files, which is exactly what it would get if no encoder
    // were installed at all.
    unawaited(transcoder.init(overridePath: _db.getSetting(SettingKeys.ffmpegPath)));

    await _refreshAddresses();
    await startServer();

    if (_musicFolder != null) {
      await _watcher.watch(_musicFolder!);
      // Catch up on anything that changed while the app was closed.
      unawaited(rescan(reason: ScanReason.startup));
    }
  }

  Future<void> startServer() async {
    final result = await _server.start(
      preferredPort: _db.getIntSetting(
        SettingKeys.serverPort,
        fallback: kDefaultServerPort,
      ),
    );
    _serverPort = result.port;
    _serverError = result.error;
    if (result.port != null) {
      _db.setIntSetting(SettingKeys.serverPort, result.port!);
      try {
        await _discovery.start();
      } catch (error) {
        // Sharing the UDP port fails if another instance is up; pairing by QR
        // still works, so this is a warning rather than an error.
        _setWarning('Device discovery unavailable: ${_describe(error)}');
      }
    }
    notifyListeners();
  }

  Future<void> stopServer() async {
    await _server.stop();
    await _discovery.stop();
    _serverPort = null;
    notifyListeners();
  }

  Future<void> _refreshAddresses() async {
    _addresses = await localIPv4Addresses();
    notifyListeners();
  }

  // ------------------------------------------------------------------ folder

  /// Opens the native folder picker and adopts the chosen folder.
  Future<void> chooseFolder() async {
    String? selected;
    try {
      selected = await getDirectoryPath(
        confirmButtonText: 'Use this folder',
        initialDirectory: _musicFolder,
      );
    } catch (error) {
      _setWarning('Could not open the folder picker: ${_describe(error)}');
      return;
    }
    if (selected == null) return;
    await setMusicFolder(selected);
  }

  Future<void> setMusicFolder(String path) async {
    if (!Directory(path).existsSync()) {
      _setWarning('That folder no longer exists.');
      return;
    }

    final isNewFolder = _musicFolder != path;
    _musicFolder = path;
    _db.setSetting(SettingKeys.musicFolder, path);

    if (isNewFolder) {
      // Switching folders replaces the library rather than merging two roots.
      _db.clearTracks();
      _library.reload();
    }

    await _watcher.watch(path);
    notifyListeners();
    await rescan(reason: ScanReason.manual);
  }

  Future<void> forgetFolder() async {
    await _watcher.stop();
    _db.deleteSetting(SettingKeys.musicFolder);
    _db.clearTracks();
    _musicFolder = null;
    _issues = const [];
    _bumpLibraryVersion();
    _library.reload();
    notifyListeners();
  }

  // -------------------------------------------------------------------- scan

  /// Re-reads the music folder.
  ///
  /// Files whose size and modification time are unchanged are skipped, which
  /// makes routine rescans nearly free. Pass [force] to re-hash and re-read
  /// tags for everything — the escape hatch for a library that looks wrong
  /// (missing artwork, stale titles) rather than a routine operation.
  Future<void> rescan({
    ScanReason reason = ScanReason.manual,
    bool force = false,
  }) async {
    final folder = _musicFolder;
    if (folder == null) return;

    if (_isScanning) {
      // Dropping this would lose the change that prompted it. Copying an album
      // in while the startup scan is still running is exactly when that
      // happens, and the new songs would then stay invisible until something
      // else disturbed the folder — or the app was restarted. Remember the ask
      // and honour it once the current pass finishes.
      _rescanAgain = true;
      _rescanAgainForce = _rescanAgainForce || force;
      return;
    }

    _isScanning = true;
    _scanReason = reason;
    _scanProgress = null;
    _warning = null;
    notifyListeners();
    _startProgressTicker();

    try {
      final known = <String, KnownFile>{};
      if (!force) {
        _db.sourceFileStates().forEach((path, state) {
          known[path] = (
            id: state.id,
            size: state.size,
            modifiedMs: state.modifiedMs,
            hash: state.hash,
            hasSpec: state.hasSpec,
          );
        });
      }

      final idByHash = <String, String>{};
      for (final track in _db.allTracks()) {
        idByHash[track.hash] = track.id;
      }

      final result = await _scanner.scan(
        folderPath: folder,
        artworkDirPath: AppPaths.instance.artworkDir.path,
        knownByPath: known,
        idByHash: idByHash,
        // Deliberately not notifying here: the scanner reports every file, and
        // a listener rebuild per file is far more work than the reading is.
        // The ticker below repaints at a rate a progress bar can actually show.
        onProgress: (progress) {
          _scanProgress = progress;
          _progressPending = true;
        },
      );

      final removedIds = <String>[];
      _db.sourceFileStates().forEach((path, state) {
        if (!result.seenPaths.contains(path)) removedIds.add(state.id);
      });
      // A file that moved keeps its id, so don't delete a row the scan just
      // re-registered under a new path.
      final keptIds = result.upserts.map((t) => t.id).toSet();
      removedIds.removeWhere(keptIds.contains);

      _db.upsertTracks(result.upserts);
      _db.deleteTracks(removedIds);

      _issues = result.issues;
      _lastScanAt = DateTime.now();

      if (result.upserts.isNotEmpty || removedIds.isNotEmpty) {
        _bumpLibraryVersion();
        _library.reload();
      }
    } on FileSystemException catch (error) {
      _setWarning('Music folder unavailable: ${error.osError?.message ?? error.message}');
    } catch (error) {
      _setWarning('Scan failed: ${_describe(error)}');
    } finally {
      _stopProgressTicker();
      _isScanning = false;
      _scanProgress = null;
      notifyListeners();

      if (_rescanAgain) {
        _rescanAgain = false;
        final again = _rescanAgainForce;
        _rescanAgainForce = false;
        // Not awaited: this call's caller asked for the pass that just ended.
        unawaited(rescan(reason: ScanReason.watcher, force: again));
      }
    }
  }

  /// Publishes scan progress at a fixed, modest rate.
  ///
  /// A scan reports each file it reads, which on a real library is thousands of
  /// updates. Turning every one of those into a listener notification rebuilds
  /// the window far faster than it can paint, and on Windows the churn also
  /// floods the accessibility bridge — the scan then looks frozen and the
  /// finished count never appears until something else forces a frame. Ten
  /// updates a second is more than a progress bar can express anyway.
  void _startProgressTicker() {
    _progressTicker?.cancel();
    _progressPending = false;
    _progressTicker = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) {
        if (!_progressPending) return;
        _progressPending = false;
        notifyListeners();
      },
    );
  }

  void _stopProgressTicker() {
    _progressTicker?.cancel();
    _progressTicker = null;
    _progressPending = false;
  }

  void _bumpLibraryVersion() => _db.setIntSetting(
        SettingKeys.libraryVersion,
        libraryVersion + 1,
      );

  /// A phone hearted a song, and the computer has just written it down.
  ///
  /// Two consequences, and both are wanted. The library store is re-read so
  /// the heart appears on this screen too — the same song, the same library,
  /// and no reason for the two to disagree while both apps are open. And the
  /// library version moves, which is how the *other* paired phones find out:
  /// there is no push channel here, only phones that come and look, and the
  /// version is the one thing that tells them there is something to look at.
  ///
  /// Reloading the whole library for one bit is more work than the change
  /// deserves, and is done anyway because it is the only path that keeps every
  /// derived grouping honest. This happens at the speed a person taps a heart,
  /// not at the speed of a scan.
  void _handleRemoteLike() {
    _bumpLibraryVersion();
    _library.reload();
    notifyListeners();
  }

  // ----------------------------------------------------------------- pairing

  /// Opens a pairing window and keeps the countdown fresh for the UI.
  void beginPairing() {
    _pairingSession = _pairing.begin();
    _pairingTicker?.cancel();
    _pairingTicker = Timer.periodic(const Duration(seconds: 1), (timer) {
      final session = _pairingSession;
      if (session == null || session.isExpired) {
        timer.cancel();
        _pairingSession = null;
      }
      notifyListeners();
    });
    unawaited(_refreshAddresses());
    notifyListeners();
  }

  void cancelPairing() {
    _pairing.cancel();
    _pairingTicker?.cancel();
    _pairingSession = null;
    notifyListeners();
  }

  void forgetDevice(String deviceId) {
    _pairing.forget(deviceId);
    notifyListeners();
  }

  Future<void> rename(String name) async {
    await DeviceIdentity.rename(_db, name);
    _identity = DeviceIdentity(id: _identity.id, name: name.trim());
    notifyListeners();
  }

  void dismissWarning() {
    _warning = null;
    notifyListeners();
  }

  void _setWarning(String message) {
    _warning = message;
    notifyListeners();
  }

  String _describe(Object error) {
    if (error is FileSystemException) {
      return error.osError?.message ?? error.message;
    }
    if (error is SocketException) {
      return error.osError?.message ?? error.message;
    }
    return error.toString();
  }

  @override
  void dispose() {
    _stopProgressTicker();
    _pairingTicker?.cancel();
    unawaited(_watcher.stop());
    unawaited(_server.stop());
    unawaited(_discovery.stop());
    transcoder.removeListener(notifyListeners);
    transcoder.dispose();
    super.dispose();
  }

  // ------------------------------------------------------- converted copies

  /// Throws away every converted copy. They rebuild on demand, so this costs
  /// time on the next sync and nothing else.
  Future<int> clearTranscodeCache() async {
    final freed = await transcoder.clearCache();
    notifyListeners();
    return freed;
  }

  void setTranscodeCacheLimit(int bytes) {
    transcoder.cacheLimitBytes = bytes;
    _db.setIntSetting(SettingKeys.transcodeCacheLimitBytes, bytes);
    notifyListeners();
  }

  /// Points at a different ffmpeg, or back at the bundled one when [path] is
  /// null. Re-probes immediately so settings can report the result.
  Future<void> setEncoderPath(String? path) async {
    if (path == null || path.trim().isEmpty) {
      _db.deleteSetting(SettingKeys.ffmpegPath);
    } else {
      _db.setSetting(SettingKeys.ffmpegPath, path.trim());
    }
    await transcoder.init(overridePath: _db.getSetting(SettingKeys.ffmpegPath));
    notifyListeners();
  }
}

/// Why a scan is running — lets the UI describe it accurately.
enum ScanReason { manual, startup, watcher }
