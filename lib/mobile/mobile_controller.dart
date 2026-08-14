import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_info.dart';
import '../core/audio/sync_profile.dart';
import '../core/database/app_database.dart';
import '../core/models/device.dart';
import '../core/models/sync_status.dart';
import '../core/models/track.dart';
import '../core/networking/discovery.dart';
import '../core/networking/protocol.dart';
import '../core/networking/subnet_scanner.dart';
import '../core/services/app_paths.dart';
import '../core/services/background_time.dart';
import '../core/services/device_identity.dart';
import '../core/services/library_store.dart';
import '../core/services/secret_store.dart';
import '../core/services/sync_activity.dart';
import '../core/utils/formatting.dart';
import 'connection/library_client.dart';
import 'storage/storage_manager.dart';
import 'sync/like_outbox.dart';
import 'sync/sync_engine.dart';
import 'sync/sync_run.dart';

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
        _engine = SyncEngine(database: database, library: library, paths: paths),
        storage = StorageManager(
          database: database,
          library: library,
          paths: paths,
        ) {
    // Wired here rather than where the app is assembled, so the outbox is
    // attached by the same object that owns the connection to the computer.
    // The desktop's controller claims the same hook for its own purpose; a
    // screen calls `LibraryStore.setLiked` and never has to know which of the
    // two it is running under.
    library.likeSink = _publishLike;
  }

  final AppDatabase _db;
  final LibraryStore _library;
  DeviceIdentity _identity;
  final SyncEngine _engine;

  /// The size limit on downloaded music, and what it removes to hold it.
  ///
  /// Public for the same reason the desktop's transcoder is: settings reads
  /// and writes it directly, and mirroring a dozen getters through here would
  /// only hide where the state lives.
  final StorageManager storage;

  static const _discovery = DiscoveryClient();
  static const _scanner = SubnetScanner();

  /// The sync's progress where it can be seen without opening the app.
  ///
  /// A no-op on everything except an iPhone new enough for Live Activities,
  /// and on iPhones where the widget extension did not survive sideloading —
  /// so nothing here is conditional and nothing here can fail a sync.
  final SyncActivity _activity = SyncActivity();

  /// Keeps the pairing token out of the database on the platforms that offer
  /// somewhere better. A no-op everywhere else.
  final SecretStore _secrets = SecretStore();

  /// Holds the app awake for the few seconds after it is backgrounded, and
  /// tells us when iOS wants them back.
  late final BackgroundTime _backgroundTime =
      BackgroundTime(onExpiring: _pauseForBackground);

  PairedDevice? _server;
  LinkState _link = LinkState.unpaired;
  SyncStatus _sync = const SyncStatus();
  SyncPlan? _plan;
  String? _error;
  bool _busy = false;
  DateTime? _lastCheckedAt;
  Compatibility _updateNeeded = Compatibility.ok;
  String _serverVersion = '';

  /// What the paired computer last said it speaks.
  ///
  /// Kept because one feature has to ask: a like is only sent to a computer
  /// that can keep it, and asking first is cleaner than posting to every
  /// computer and reading the 404s. Assumed to be the oldest protocol there has
  /// ever been until a status reply says otherwise.
  int _serverProtocol = 1;
  bool _stopping = false;
  bool _pausedByBackground = false;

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

  /// True from the moment Stop is pressed until the transfer has actually let
  /// go. Short — a fraction of a second — but the button has to stop looking
  /// like it did nothing, which is the whole complaint being answered.
  bool get isStopping => _stopping;

  /// An earlier sync that did not finish, still holding its place in the queue.
  ///
  /// Present after the app was closed mid-transfer, after Stop, and after the
  /// computer went to sleep. Null once a run completes.
  ///
  /// Cached rather than read on demand: this is asked for during a build, and
  /// the only thing that ever writes it is a run of this engine — so the moment
  /// it can have changed is known exactly, and re-reading the database on every
  /// frame to find that out would be work done for nothing.
  SyncRun? get pausedRun => _sync.isRunning ? null : _pausedRun;
  SyncRun? _pausedRun;

  void _reloadPausedRun() => _pausedRun = SyncRun.load(_db);

  /// How many songs an interrupted run still has to fetch.
  int get pausedRemaining => pausedRun?.remaining ?? 0;

  bool get autoSync => _db.getBoolSetting(SettingKeys.autoSync, fallback: true);

  /// Whether this phone has been asked how it wants to sync.
  bool get hasChosenSyncSetup =>
      _db.getBoolSetting(SettingKeys.syncSetupDone);

  void markSyncSetupDone() => _db.setBoolSetting(SettingKeys.syncSetupDone, true);

  /// How much of each song this phone asks for.
  SyncProfile get downloadProfile =>
      SyncProfile.fromId(_db.getSetting(SettingKeys.downloadProfile));

  /// Downloaded songs that came over at some other quality.
  List<Track> get atOtherQuality => _plan?.otherQuality ?? const [];

  /// Changes the quality future downloads arrive at.
  ///
  /// Deliberately does not touch anything already on the phone. Those files
  /// play, and re-fetching a whole library is an evening — so it is offered on
  /// the sync screen and never done on the strength of a tap in settings.
  void setDownloadProfile(SyncProfile profile) {
    _db.setSetting(SettingKeys.downloadProfile, profile.id);
    final plan = _plan;
    if (plan != null) {
      _plan = SyncPlan(
        missing: plan.missing,
        orphaned: plan.orphaned,
        libraryVersion: plan.libraryVersion,
        otherQuality:
            SyncEngine.tracksAtOtherQuality(_library.tracks, profile),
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
      deviceName: _identity.name,
    );
  }

  /// This phone's own id and name.
  DeviceIdentity get identity => _identity;

  /// Renames this phone.
  ///
  /// The name is what the computer lists under its paired devices, and it now
  /// travels on every request — so a rename shows up there on the next sync
  /// rather than being stuck at whatever it was called on pairing day.
  Future<void> rename(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == _identity.name) return;
    await DeviceIdentity.rename(_db, trimmed);
    _identity = DeviceIdentity(id: _identity.id, name: trimmed);
    notifyListeners();
  }

  // ------------------------------------------------------------- lifecycle

  Future<void> init() async {
    _library.reload();
    // The row's token may be empty, with the real one in the key store — and
    // on a pairing made by an older build it is the other way round, which
    // `reveal` also fixes on its way past.
    _server = await _secrets.reveal(_db.devices().firstOrNull);
    _link = _server == null ? LinkState.unpaired : LinkState.offline;

    // Surfaced before anything touches the network, so a phone reopened mid-way
    // through a large sync says "431 of 700, paused" on its first frame rather
    // than showing an idle screen that suddenly turns into a running one.
    _reloadPausedRun();
    final interrupted = _pausedRun;
    if (interrupted != null) {
      _sync = SyncStatus(
        phase: SyncPhase.idle,
        completed: interrupted.completed,
        total: interrupted.total,
        failures: interrupted.failures,
        message: '${interrupted.remaining} '
            '${interrupted.remaining == 1 ? 'song' : 'songs'} left from the '
            'last sync.',
      );
    } else {
      // No queue left, so any Lock Screen card still offering to continue one
      // is a leftover from a run the phone killed the app in the middle of.
      // Nothing else will ever clear it: the app that started it is gone, and
      // only this one can end it.
      _activity.hide();
    }
    notifyListeners();

    if (_server == null) return;

    await connect();
    if (_link != LinkState.connected) return;

    // An unfinished run comes first and is continued as it stands. Asking the
    // computer for the whole library again would be right eventually and wrong
    // now: it costs a round trip over the same Wi-Fi the transfers need, and
    // its answer cannot change what is already queued.
    if (interrupted != null && autoSync) {
      // Likes owed from the last time this phone was away go out regardless.
      // They are a few hundred bytes and they are the only thing here the
      // computer cannot work out for itself.
      await _flushLikes();
      await resumeSync();
      return;
    }

    await refresh(autoDownload: autoSync && interrupted == null);
  }

  // ------------------------------------------------------------- app moving

  /// Called when the app leaves the foreground.
  ///
  /// A transfer that is suspended mid-socket comes back as a broken connection,
  /// which the sync would otherwise report as a failure and then start over —
  /// so a sync must always be stopped deliberately rather than frozen. The
  /// question is only *when*.
  ///
  /// Not immediately. iOS does not suspend an app the moment it is backgrounded;
  /// it suspends it once the app stops asking not to be, and asking is worth
  /// about half a minute. Stopping at the first opportunity threw that away and
  /// made the Lock Screen say "paused" a second after anyone looked away from
  /// it, which reads as a feature that does not work. So the time is borrowed,
  /// the sync carries on inside it, and it stops when iOS says the time is up.
  ///
  /// While music is playing none of this applies: the app keeps running under
  /// the audio background mode and the sync genuinely continues.
  void handleBackgrounded({required bool keepRunning}) {
    if (!_sync.isRunning || keepRunning) return;

    unawaited(_backgroundTime.hold().then((held) {
      if (held) return;
      // Nothing was lent — an older iPhone, or a platform with no such idea.
      // Then this is the old behaviour, which was always the safe one.
      _pauseForBackground();
    }));

    notifyListeners();
  }

  /// Stops the run and says so on the Lock Screen, in that order.
  ///
  /// The activity is told directly rather than through the engine's own status
  /// callback, because the cancellation only lands once the transfer in flight
  /// has been torn down and the app may be frozen before that happens. The
  /// truth is known now, so it is sent now.
  void _pauseForBackground() {
    if (!_sync.isRunning) return;
    // Set here rather than on the way out, because this is the moment the run
    // actually stops — and on Android it never arrives. Marking the intention
    // earlier meant a phone that had gone on syncing the whole time was asked
    // to "resume" on the way back in, which started a second run alongside the
    // first. iOS could reach that too, by returning inside the borrowed half
    // minute; Android would have reached it every time.
    _pausedByBackground = true;
    _engine.cancel();
    _activity.showPaused(completed: _sync.completed, total: _sync.total);
    notifyListeners();
  }

  /// Called when the app comes back to the foreground.
  Future<void> handleForegrounded() async {
    // Given back whether or not it was used. An app that holds background time
    // it no longer needs is given less of it the next time it asks.
    await _backgroundTime.release();

    if (!_pausedByBackground) return;
    _pausedByBackground = false;
    if (!autoSync || pausedRun == null) return;
    await resumeSync();
  }

  /// Continues an interrupted run from where it stopped.
  ///
  /// Rows the computer no longer advertises, and songs that arrived by some
  /// other route in the meantime, are dropped from the queue rather than
  /// attempted — but the run keeps its original total, so the progress bar
  /// stays the same length it was before the interruption.
  Future<void> resumeSync() async {
    // A run in flight is already doing this. The queue on disk is rewritten
    // after every song, so it looks exactly like an interrupted run to anyone
    // who only reads it — which is why this asks the engine instead.
    if (_sync.isRunning) return;

    _reloadPausedRun();
    final run = _pausedRun;
    final device = _server;
    if (run == null || device == null) return;

    if (_link != LinkState.connected) {
      await connect();
      if (_link != LinkState.connected) return;
    }

    final byId = {for (final track in _library.tracks) track.id: track};
    final queue = <Track>[
      for (final id in run.pending)
        if (byId[id] case final track?)
          if (track.syncState != SyncState.downloaded) track,
    ];

    if (queue.isEmpty) {
      // Everything the run was waiting for arrived by some other route, or was
      // removed from the computer's library while the phone was away.
      SyncRun.clear(_db);
      _pausedRun = null;
      _sync = const SyncStatus();
      notifyListeners();
      await refresh();
      return;
    }

    final client = _clientFor(device);
    if (client == null) return;

    _engine.beginRun();
    _stopping = false;
    await _runDownload(
      client,
      queue,
      closeClient: true,
      completedBefore: run.completed,
      failuresBefore: run.failures,
      runTotal: run.total,
    );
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
      await _remember(updated);
      _server = updated;
      if (await _probe(updated)) return;
    }

    _link = LinkState.offline;
    _lastCheckedAt = DateTime.now();
    notifyListeners();
  }

  /// Writes the paired computer down, with its token kept wherever this
  /// platform keeps secrets.
  ///
  /// Always via this rather than `upsertDevice` directly: the row that reaches
  /// SQLite carries an empty token on Android, and a single call site that
  /// forgot would put the real one back.
  Future<void> _remember(PairedDevice device) async =>
      _db.upsertDevice(await _secrets.protect(device));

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
        await _remember(_server!);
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
      await _remember(_server!);
      _updateNeeded = Compatibility.ok;
      _serverVersion = status.appVersion;
      _serverProtocol = status.protocolVersion;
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
      await _remember(device);
      _db.setSetting(SettingKeys.pairedServerId, device.id);

      _server = device;
      _link = LinkState.connected;
      _busy = false;
      // A pairing that has been accepted is finished. It used to keep the
      // caller waiting here for the library to be read and then for every song
      // on it to transfer — minutes, on a camera screen with a spinner over it,
      // during which the only way to discover it had worked was to give up and
      // leave. Whatever happens next is the next screen's business.
      notifyListeners();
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
    if (device != null) {
      _db.deleteDevice(device.id);
      await _secrets.forget(device.id);
    }
    _db.deleteSetting(SettingKeys.pairedServerId);
    _server = null;
    _plan = null;
    _link = LinkState.unpaired;
    notifyListeners();
  }

  // ------------------------------------------------------------------ likes

  /// True while a flush is in flight, so a handful of quick taps produce one
  /// conversation with the computer rather than one each.
  bool _flushingLikes = false;

  /// How many likes this phone is still holding on the computer's behalf.
  ///
  /// Zero almost always. Non-zero after hearting something away from home,
  /// which is the ordinary case this queue exists for.
  int get undeliveredLikes => LikeOutbox.load(_db).length;

  /// Called by [LibraryStore] the moment a like has been stored on this phone.
  ///
  /// Written down before it is sent, and sent without being waited for. The
  /// heart has to fill under the finger — including on a phone in a field with
  /// no computer for miles — so the network cannot be on the path between the
  /// tap and the screen.
  void _publishLike(Track track, bool liked) {
    LikeOutbox.load(_db)
      ..record(PendingLike(
        trackId: track.id,
        hash: track.hash,
        liked: liked,
        at: track.likedAt ?? DateTime.now(),
      ))
      ..save(_db);
    unawaited(_flushLikes());
  }

  /// Delivers whatever likes are owed, and keeps whatever cannot be delivered.
  ///
  /// Deliberately silent. Nothing here changes a status banner or reports an
  /// error: a computer that is asleep is the normal state of affairs for a
  /// phone, the like is safely on disk either way, and telling somebody their
  /// heart has not synced yet would be raising an alarm about a thing that is
  /// working exactly as designed.
  Future<void> _flushLikes() async {
    if (_flushingLikes) return;
    final device = _server;
    if (device == null || _link != LinkState.connected) return;

    // Asked rather than attempted. A computer from before protocol
    // [kLikesProtocol] answers 404 to every one of these, and posting a
    // library's worth of likes at a wall to find that out would be slower and
    // no more informative than reading the version it already told us.
    if (_serverProtocol < kLikesProtocol) return;
    if (LikeOutbox.load(_db).isEmpty) return;

    final client = _clientFor(device);
    if (client == null) return;

    _flushingLikes = true;
    try {
      while (true) {
        final owed = LikeOutbox.load(_db).entries;
        if (owed.isEmpty) return;

        for (final like in owed) {
          try {
            await client.setLiked(
              trackId: like.trackId,
              hash: like.hash,
              liked: like.liked,
              likedAt: like.at,
            );
          } on LibraryClientException {
            // Asleep, unreachable, or a pairing that was revoked. The queue is
            // the entire point: what is left stays where it is and goes out
            // the next time this phone finds its computer.
            return;
          }

          // Re-read rather than mutating the snapshot, because a tap during
          // the request above has already been written to disk and must not be
          // overwritten by a view of the queue taken before it existed.
          //
          // Forgotten whether the computer said yes or no. A no is a 404 — an
          // old build, or a song that is no longer in its library — and
          // neither improves by being asked again.
          final current = LikeOutbox.load(_db);
          if (current.holds(like)) {
            current
              ..forget(like.hash)
              ..save(_db);
          }
        }
      }
    } finally {
      _flushingLikes = false;
      client.close();
    }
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

    // Armed here rather than when the transfers begin, and armed even for a
    // metadata-only check. A signal left in its cancelled state would silently
    // skip the artwork half of the next check — and a Stop pressed *during* a
    // check still has to survive into the download that follows it, which it
    // does, because that happens after this point.
    _engine.beginRun();
    _stopping = false;

    _busy = true;
    _sync = _sync.copyWith(phase: SyncPhase.checking, clearMessage: true);
    _error = null;
    notifyListeners();

    try {
      // Before the library is read, not after. The computer's answer is
      // authoritative about likes, so anything this phone still owes it has to
      // arrive first — otherwise the merge spends its time defending a like
      // against a reply that would have contained it.
      await _flushLikes();
      _plan = await _engine.refreshMetadata(client, profile: downloadProfile);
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
    // A run that was interrupted is continued rather than recomputed. Both end
    // up fetching the same songs, but only one of them keeps the count.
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

  /// Downloads a specific selection — one song, or a whole album.
  Future<void> downloadTracks(List<Track> tracks) async {
    final device = _server;
    if (device == null || tracks.isEmpty) return;

    _engine.beginRun();
    _stopping = false;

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
    int completedBefore = 0,
    int failuresBefore = 0,
    int? runTotal,
  }) async {
    // A stop pressed while the library was being checked is a stop. Starting
    // the transfers anyway is exactly the behaviour that made the button feel
    // ignored.
    if (_engine.isCancelled) {
      _stopping = false;
      notifyListeners();
      return;
    }

    _busy = true;
    notifyListeners();
    try {
      if (!await _makeRoomFor(tracks)) {
        // The budget says no and nothing may be removed to change that. Better
        // to say so before an hour of transfers than to fill the phone and
        // fail on the last song.
        return;
      }

      await _engine.download(
        client: client,
        tracks: tracks,
        profile: downloadProfile,
        completedBefore: completedBefore,
        failuresBefore: failuresBefore,
        runTotal: runTotal,
        onStatus: (status) {
          _sync = status;
          _publishActivity(status);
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
        otherQuality: SyncEngine.tracksAtOtherQuality(
          _library.tracks,
          downloadProfile,
        ),
      );
    } finally {
      _busy = false;
      _stopping = false;
      // The engine is the only thing that writes the queue, and it has just
      // finished doing so — either clearing it because the run completed, or
      // leaving what is still owed.
      _reloadPausedRun();
      if (closeClient) client.close();
      notifyListeners();
    }
  }

  /// Mirrors the sync's own status onto the Lock Screen and Dynamic Island.
  ///
  /// Hung off the engine's status callback rather than given a path of its own
  /// through the sync, so that there is one description of what is happening
  /// and the outside of the phone cannot drift from the inside of it.
  void _publishActivity(SyncStatus status) {
    switch (status.phase) {
      case SyncPhase.checking:
      case SyncPhase.downloading:
        _activity.showProgress(status);
      case SyncPhase.done:
        _activity.showFinished(
          completed: status.completed,
          total: status.total,
          failures: status.failures,
        );
      case SyncPhase.idle:
      case SyncPhase.failed:
        // Stopped by hand, or given up on because the computer went away.
        // Both come to the same thing for anyone glancing at the phone: the
        // queue is still there and opening the app continues it. A run that
        // never put an activity on screen shows nothing here either.
        _activity.showPaused(completed: status.completed, total: status.total);
    }
  }

  /// Clears space for [tracks] if the storage budget requires it.
  ///
  /// Returns false when the download must not go ahead. The estimate is made
  /// from the chosen profile rather than the computer's file sizes, because
  /// under any converting profile the latter is an over-estimate — sometimes
  /// by a factor of five — and refusing a sync that would comfortably have fit
  /// is a worse failure than being slightly optimistic.
  Future<bool> _makeRoomFor(List<Track> tracks) async {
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

    // Whatever is being fetched right now must survive the clean-up, or a sync
    // could delete the song it is about to download.
    final keep = {for (final track in tracks) track.id};
    final plan = storage.planEviction(incomingBytes: incoming, keep: keep);
    if (plan.isEmpty) return true;

    if (!storage.autoFree) {
      _sync = SyncStatus(
        phase: SyncPhase.failed,
        message: 'This would go over your ${formatBytes(budget)} storage '
            'limit. Raise the limit, or turn on making room automatically, or '
            'remove some downloads first.',
      );
      _error = _sync.message;
      return false;
    }

    await storage.apply(plan);
    notifyListeners();
    return true;
  }

  /// Stops the run. Takes effect inside the current transfer, not after it.
  ///
  /// The queue is kept, so this is a pause with a truthful name: the songs
  /// already here stay, the half-received one keeps the bytes it has, and
  /// "Resume" continues rather than starting the file again.
  void cancelSync() {
    if (!_sync.isRunning) return;
    _stopping = true;
    _engine.cancel();
    notifyListeners();
  }

  /// Throws away an interrupted run without continuing it.
  ///
  /// Only the *queue* is discarded. Every song that already arrived is on the
  /// phone and stays there; the sync screen simply works out what is missing
  /// from scratch next time.
  void forgetPausedRun() {
    SyncRun.clear(_db);
    _pausedRun = null;
    _sync = const SyncStatus();
    // There is no longer a run to continue, so a Lock Screen still offering to
    // continue it would be wrong within the second.
    _activity.hide();
    notifyListeners();
  }

  /// Removes the least recently played downloads until the library fits the
  /// budget again. Returns the bytes recovered.
  Future<int> freeUpSpace() async {
    final plan = storage.planEviction();
    if (plan.isEmpty) return 0;
    final freed = await storage.apply(plan);
    notifyListeners();
    return freed;
  }

  void setStorageBudget(int? bytes) {
    storage.budget = bytes;
    notifyListeners();
  }

  void setAutoFreeSpace(bool value) {
    storage.autoFree = value;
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

  /// Deletes every downloaded file on this phone.
  ///
  /// The rows stay, so the library still lists everything the computer has —
  /// the songs are simply not here any more, which is exactly the state the
  /// sync screen then offers to fix.
  Future<int> removeAllDownloads() async {
    final downloaded = _library.downloadedTracks;
    if (downloaded.isEmpty) return 0;
    final freed = await _engine.removeDownloads(downloaded);
    await _refreshPlan();
    notifyListeners();
    return freed;
  }

  /// Recomputes what is still missing after downloads were removed.
  Future<void> _refreshPlan() async {
    _plan = SyncPlan(
      missing: _library.tracks
          .where((t) => t.syncState != SyncState.downloaded)
          .toList(),
      orphaned: _plan?.orphaned ?? const [],
      libraryVersion: _plan?.libraryVersion ?? 0,
      otherQuality:
          SyncEngine.tracksAtOtherQuality(_library.tracks, downloadProfile),
    );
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
