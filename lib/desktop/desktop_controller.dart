import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/app_info.dart';
import '../core/database/app_database.dart';
import '../core/diagnostics/log.dart';
import '../core/diagnostics/log_event.dart';
import '../core/models/device.dart';
import '../core/models/intake.dart';
import '../core/models/invite.dart';
import '../core/models/music_library.dart';
import '../core/networking/discovery.dart';
import '../core/networking/network_info.dart';
import '../core/networking/protocol.dart';
import '../core/services/app_paths.dart';
import '../core/services/device_identity.dart';
import '../core/services/library_store.dart';
import '../core/sync/remote_library_connections.dart';
import 'cleanup/cleanup_service.dart';
import 'intake/intake_service.dart';
import 'intake/music_place.dart';
import 'relay/relay_manager.dart';
import 'scanner/library_scanner.dart';
import 'server/invite_manager.dart';
import 'server/library_server.dart';
import 'server/pairing_manager.dart';
import 'server/webdav_handler.dart';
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
  }) : _db = database,
       _library = library,
       _identity = identity {
    // This computer's own client half: browsing, pairing with and pulling
    // music from somebody else's library while still hosting its own — see
    // `RemoteLibraryConnections` for why the two directions of a pairing now
    // need separate tables, and `useRemoteComputersTable` for which one this
    // is. No `storage:` — a desktop has no download-budget UI yet, so its
    // downloads are unlimited, exactly like the `storage == null` branch
    // `RemoteLibraryConnections` already has for that case.
    remoteComputers = RemoteLibraryConnections(
      database: _db,
      library: _library,
      paths: paths,
      identity: _identity,
      useRemoteComputersTable: true,
    );
    remoteComputers.addListener(notifyListeners);
    _pairing = PairingManager(_db);
    _invites = InviteManager(_db);
    _relay = RelayManager(database: _db, portProvider: () => _serverPort);
    _relay.addListener(notifyListeners);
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
      invites: _invites,
      statusProvider: _currentStatus,
      transcoder: transcoder,
      onLikeChanged: _handleRemoteLike,
      webdavCredentials: _webdavCredentials,
    );
    _discovery = DiscoveryResponder(statusProvider: _currentStatus);
    _watcher = FolderWatcher(
      onChanged: () => rescan(reason: ScanReason.watcher),
      onError: (error) => _setWarning(
        _describe(error),
        subsystem: LogSubsystem.scanner,
        note: 'Folder watcher stopped',
        error: error,
      ),
    );
    intake = IntakeService(db: _db);
    intake.addListener(notifyListeners);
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

  /// This computer's own connections out to other libraries — browsing,
  /// pairing and downloading, the same as a phone does. Public for the same
  /// reason `transcoder` and `intake` are: the connect and libraries screens
  /// read and act on it directly, and routing that through a dozen getters
  /// here would only hide where the state lives.
  late final RemoteLibraryConnections remoteComputers;

  late final PairingManager _pairing;
  late final InviteManager _invites;
  late final RelayManager _relay;
  late final LibraryServer _server;

  /// Makes the smaller copies phones ask for. Public because the settings
  /// screen reports on it directly — whether an encoder was found, how much
  /// the cache is holding — and routing that through a dozen getters here
  /// would only obscure where the state actually lives.
  late final TranscodeService transcoder;
  late final DiscoveryResponder _discovery;
  late final FolderWatcher _watcher;

  /// Brings scattered music into the sandbox. Public for the same reason
  /// [transcoder] is: the setup flow reports on it directly, and forwarding a
  /// dozen getters through here would only hide where the state lives.
  late final IntakeService intake;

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

  bool get webdavEnabled => _db.getBoolSetting(SettingKeys.webdavEnabled);
  String get webdavUsername =>
      _db.getSetting(SettingKeys.webdavUsername) ?? 'swayve';
  String? get webdavPassword => _db.getSetting(SettingKeys.webdavPassword);

  /// What [LibraryServer] asks on every `/dav` request. Null — sharing off —
  /// is indistinguishable from a build with no WebDAV wiring at all, which is
  /// deliberate: see the callback's own doc comment there.
  WebDavCredentials? _webdavCredentials() {
    final password = webdavPassword;
    if (!webdavEnabled || password == null) return null;
    return (username: webdavUsername, password: password);
  }

  /// Turns WebDAV sharing on or off. A username and password are generated
  /// the first time it is switched on and then kept for good — rotating them
  /// on every toggle would break a client's saved connection for no reason.
  void setWebdavEnabled(bool enabled) {
    if (enabled && webdavPassword == null) {
      _db.setSetting(SettingKeys.webdavUsername, 'swayve');
      _db.setSetting(SettingKeys.webdavPassword, _randomWebdavPassword());
    }
    _db.setBoolSetting(SettingKeys.webdavEnabled, enabled);
    notifyListeners();
  }

  void regenerateWebdavPassword() {
    _db.setSetting(SettingKeys.webdavPassword, _randomWebdavPassword());
    notifyListeners();
  }

  String _randomWebdavPassword() {
    final random = Random.secure();
    final bytes = List<int>.generate(18, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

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
    // Otherwise a computer this desktop connected out to is forgotten on
    // every restart until something else happens to call it — see
    // `MobileController.init`, which loads its own equivalent registry the
    // same way.
    await remoteComputers.loadDevices();
    notifyListeners();

    // `MobileController.init` follows its own `loadDevices` with a `refresh`
    // for exactly this reason: pairing only exchanges a token, so a computer
    // that connected out to another one and never had `refresh` called again
    // — an interrupted first run, a restart before background sync got to
    // it — would otherwise sit at Connected and NOTHING MIRRORED YET
    // forever, since nothing else is going to ask for its track listing on
    // this desktop's behalf. `autoDownload` stays off: unlike a phone this
    // is a second full library, not offline storage to keep topped up, and a
    // desktop that wants everything already has "Sync" for that.
    if (remoteComputers.devices.isNotEmpty) {
      unawaited(remoteComputers.refresh());
    }

    // Finding the encoder means running it, which is fast but not instant.
    // Nothing above waits on it: a phone that connects in the first second
    // gets original files, which is exactly what it would get if no encoder
    // were installed at all.
    unawaited(
      transcoder.init(overridePath: _db.getSetting(SettingKeys.ffmpegPath)),
    );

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
        _setWarning(
          'Device discovery unavailable: ${_describe(error)}',
          subsystem: LogSubsystem.network,
          note: 'Discovery responder could not start',
          data: {'port': _serverPort},
          error: error,
        );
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
      _setWarning(
        'Could not open the folder picker: ${_describe(error)}',
        subsystem: LogSubsystem.storage,
        note: 'Folder picker could not be opened',
        error: error,
      );
      return;
    }
    if (selected == null) return;
    await setMusicFolder(selected);
  }

  Future<void> setMusicFolder(String path) async {
    if (!Directory(path).existsSync()) {
      _setWarning(
        'That folder no longer exists.',
        subsystem: LogSubsystem.storage,
        note: 'Music folder is gone',
        data: {'folder': path},
      );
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

  /// Takes [path] as the sandbox without scanning it yet.
  ///
  /// [setMusicFolder]'s sibling, and the difference is the scan. That one is
  /// somebody pointing at a folder full of music, so reading it immediately is
  /// the whole intent. This one runs a moment before intake starts writing
  /// into an empty folder, and scanning it now would read nothing, at length,
  /// while competing for the disk the transfer is about to need. The scan that
  /// matters comes afterwards, from [_rescanAfterIntake], carrying the hashes
  /// intake measured on the way past.
  ///
  /// Adopted before the transfer rather than after so that a run interrupted
  /// half way comes back to a library that already knows where its music
  /// lives — otherwise the files would be in the sandbox and the app would
  /// still be asking which folder to use.
  Future<void> adoptSandbox(String path) async {
    final directory = Directory(path);
    if (!directory.existsSync()) {
      try {
        directory.createSync(recursive: true);
      } on FileSystemException catch (error) {
        _setWarning(
          'Could not create ${p.basename(path)}: '
          '${error.osError?.message ?? error.message}',
          subsystem: LogSubsystem.storage,
          note: 'Library folder could not be created',
          data: {'folder': path},
          error: error,
        );
        return;
      }
    }

    if (_musicFolder == path) return;

    // Deliberately not clearing tracks the way [setMusicFolder] does. That
    // clears because a new folder is a different library; this is the same
    // library gaining a home, and on the path where somebody already had a
    // folder its contents are about to be exactly what they were.
    _musicFolder = path;
    _db.setSetting(SettingKeys.musicFolder, path);
    await _watcher.watch(path);
    notifyListeners();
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

  // ------------------------------------------------------------------ intake

  /// Where cleanup keeps the copies it has set aside.
  ///
  /// Read here so the scanner can be told to walk around it. Those files are
  /// inside the library folder and are still perfectly playable audio, so a
  /// scan that wandered in would re-import everything cleanup had just tidied
  /// away — and the phone would download it all again.
  CleanupService get cleanup =>
      CleanupService(sandbox: Directory(_musicFolder ?? '.'));

  /// Brings the chosen places into the sandbox and folds the result into the
  /// library.
  ///
  /// The sequencing here is the whole point, and each step is load-bearing:
  ///
  /// * The watcher is suspended first. Intake writes thousands of files into
  ///   the folder it is watching, and every pause in that burst longer than
  ///   the quiet period would otherwise start a scan across files still
  ///   arriving.
  /// * Exactly one rescan runs afterwards, which is the obligation suspending
  ///   creates — nothing is queued while suspended, so a missed rescan here
  ///   means music that is on disk and not in the library.
  /// * That rescan is handed the hashes intake already measured. Without them
  ///   it would read every byte a second time to learn what has just been
  ///   written down, which on a real library is the largest single cost in
  ///   setting one up.
  ///
  /// The watcher is resumed in a `finally`: a failed intake that left watching
  /// switched off would leave the app silently blind to new music until it was
  /// next restarted.
  Future<IntakeBatch?> bringIn({
    required List<MusicPlace> places,
    required IntakeMode mode,
  }) async {
    final sandbox = _musicFolder;
    if (sandbox == null) {
      _setWarning(
        'Choose where your library should live first.',
        subsystem: LogSubsystem.storage,
        note: 'Intake asked for before a library folder was chosen',
        data: {'places': places.length},
      );
      return null;
    }

    _watcher.suspend();
    try {
      final batch = await intake.start(
        places: places,
        mode: mode,
        sandboxPath: sandbox,
      );
      if (batch != null) await _rescanAfterIntake(batch.id);
      return batch;
    } catch (error) {
      _setWarning(
        'Could not bring your music in: ${_describe(error)}',
        subsystem: LogSubsystem.storage,
        note: 'Intake failed',
        data: {'places': places.length, 'mode': mode.name},
        error: error,
      );
      return null;
    } finally {
      _watcher.resume();
    }
  }

  /// Picks up a run that the app was closed in the middle of.
  Future<void> resumeIntake() async {
    final unfinished = _db.unfinishedIntake();
    final sandbox = _musicFolder;
    if (unfinished == null || sandbox == null) return;

    _watcher.suspend();
    try {
      await intake.resume(unfinished.id, sandboxPath: sandbox);
      await _rescanAfterIntake(unfinished.id);
    } catch (error) {
      _setWarning(
        'Could not finish bringing your music in: ${_describe(error)}',
        subsystem: LogSubsystem.storage,
        note: 'Interrupted intake could not be resumed',
        data: {'batch': unfinished.id},
        error: error,
      );
    } finally {
      _watcher.resume();
    }
  }

  /// Puts a batch's files back where they came from, and forgets them.
  Future<int> undoIntake(String batchId) async {
    _watcher.suspend();
    try {
      final restored = await intake.undo(batchId);
      await rescan(reason: ScanReason.manual);
      return restored;
    } finally {
      _watcher.resume();
    }
  }

  /// The one scan that answers for everything intake just did.
  Future<void> _rescanAfterIntake(String batchId) async {
    final hints = <String, HashHint>{};
    for (final record in _db.intakeFiles(
      batchId,
      outcome: IntakeOutcome.done,
    )) {
      final path = record.destPath;
      final hash = record.hash;
      if (path != null && hash != null) {
        hints[path] = (size: record.size, hash: hash);
      }
    }
    await rescan(reason: ScanReason.startup, hashHints: hints);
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
    Map<String, HashHint> hashHints = const {},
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
        hashHints: hashHints,
        excludePaths: {cleanup.quarantineDir.path},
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

      // The other half of the swallowing. [issues] is the per-file record of
      // everything the scan walked past — an unreadable file, a tag it could
      // not parse — and like [warning] it is a field nothing on screen reads.
      // A person does not need a list of forty filenames, so this is a log
      // fact rather than an interface one: the count is what says whether a
      // library is quietly half the size it should be, and the distinct
      // reasons are what say why without turning one scan into forty lines.
      if (result.issues.isNotEmpty) {
        final reasons = <String, int>{};
        for (final issue in result.issues) {
          reasons[issue.reason] = (reasons[issue.reason] ?? 0) + 1;
        }
        Log.warn(
          LogSubsystem.scanner,
          'Files the scan could not take',
          data: {
            'files': result.issues.length,
            'read': result.upserts.length,
            // Nested rather than spread into the top level: a reason is a
            // string the scanner chose, and one of them landing on a key this
            // map already uses would silently overwrite a count.
            'reasons': reasons,
          },
        );
      }

      if (result.upserts.isNotEmpty || removedIds.isNotEmpty) {
        _bumpLibraryVersion();
        _library.reload();
      }
    } on FileSystemException catch (error) {
      _setWarning(
        'Music folder unavailable: '
        '${error.osError?.message ?? error.message}',
        subsystem: LogSubsystem.scanner,
        note: 'Music folder could not be read',
        data: {'folder': folder, 'reason': reason.name},
        error: error,
      );
    } catch (error) {
      _setWarning(
        'Scan failed: ${_describe(error)}',
        subsystem: LogSubsystem.scanner,
        note: 'Scan failed',
        data: {'folder': folder, 'reason': reason.name},
        error: error,
      );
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
    _progressTicker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_progressPending) return;
      _progressPending = false;
      notifyListeners();
    });
  }

  void _stopProgressTicker() {
    _progressTicker?.cancel();
    _progressTicker = null;
    _progressPending = false;
  }

  void _bumpLibraryVersion() =>
      _db.setIntSetting(SettingKeys.libraryVersion, libraryVersion + 1);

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

  // ----------------------------------------------------------------- invites

  /// Every invite this computer has issued, newest first — what the Library
  /// Card screen's "Active invites" list reads.
  List<Invite> get invites => _invites.list();

  /// A fresh, shareable invite: what a new Library Card's QR points at.
  Invite createShareInvite({
    String? label,
    LibraryGrant grant = LibraryGrant.full,
    DateTime? expiresAt,
    int? maxRedemptions,
  }) {
    final invite = _invites.create(
      label: label,
      grant: grant,
      expiresAt: expiresAt,
      maxRedemptions: maxRedemptions,
    );
    notifyListeners();
    return invite;
  }

  /// Turns one invite off. Anyone who already redeemed it keeps their
  /// pairing — this stops new connections, it does not undo old ones; that
  /// is what [forgetDevice] is for.
  void revokeInvite(String id) {
    _invites.revoke(id);
    notifyListeners();
  }

  // ------------------------------------------------------------------ relay

  /// Whether an invite can currently be redeemed from off this Wi‑Fi
  /// network, and if so, at what address.
  RelayStatus get relayStatus => _relay.status;

  Future<void> enableOffLanSharing({RelayMode mode = RelayMode.quick}) =>
      _relay.start(mode: mode);

  Future<void> disableOffLanSharing() => _relay.stop();

  bool get isSignedIntoCloudflare => _relay.isSignedIntoCloudflare;
  bool get hasNamedTunnel => _relay.hasNamedTunnel;

  Future<bool> beginNamedTunnelSetup() => _relay.beginNamedTunnelSetup();
  void cancelNamedTunnelSetup() => _relay.cancelNamedTunnelSetup();
  Future<bool> createNamedTunnel(String hostname) =>
      _relay.createNamedTunnel(hostname);

  Future<void> rename(String name) async {
    await DeviceIdentity.rename(_db, name);
    _identity = DeviceIdentity(id: _identity.id, name: name.trim());
    remoteComputers.identity = _identity;
    notifyListeners();
  }

  void dismissWarning() {
    _warning = null;
    notifyListeners();
  }

  /// The one way this controller says something went wrong.
  ///
  /// Every caught failure on the computer lands here, and until Beta 1 that was
  /// the end of it: [warning] is a string no widget has ever read, so nine
  /// distinct failures — a watcher that died, discovery that could not bind, a
  /// folder picker that would not open, a sandbox that could not be created,
  /// two intake runs, and both ways a scan can fail — were caught, described in
  /// a full sentence, and then dropped on the floor. The machine that owns
  /// everybody's music was the quietest part of the product.
  ///
  /// So this now writes to both audiences at once, which is the rule the
  /// diagnostics work is built on: [message] is what a person would be shown,
  /// and [note] is one clause for whoever reads the log afterwards, with the
  /// exception itself attached rather than flattened into prose. They are
  /// separate parameters because they are genuinely different sentences — the
  /// person needs to know what to do, the developer needs to know what threw —
  /// and a single string cannot be both without being poor at one of them.
  ///
  /// [warning] is deliberately still set. Routing these into the log is the
  /// honest minimum for a beta, not a substitute for surfacing them; whatever
  /// eventually reads this field gets the same nine failures it always should
  /// have had, and now they survive the app being closed as well.
  void _setWarning(
    String message, {
    required LogSubsystem subsystem,
    required String note,
    Object? error,
    Map<String, Object?>? data,
  }) {
    Log.warn(subsystem, note, data: data, error: error);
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
    remoteComputers.removeListener(notifyListeners);
    remoteComputers.dispose();
    // Disposed rather than asked to `stop()`: dispose already force-kills the
    // cloudflared process directly, and calling the graceful path first would
    // leave its async continuation trying to `notifyListeners()` on a
    // notifier this method is about to tear down.
    _relay.removeListener(notifyListeners);
    _relay.dispose();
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
