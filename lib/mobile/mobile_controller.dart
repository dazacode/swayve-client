import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_info.dart';
import '../core/audio/sync_profile.dart';
import '../core/database/app_database.dart';
import '../core/models/device.dart';
import '../core/models/sync_status.dart';
import '../core/models/track.dart';
import '../core/models/track_availability.dart';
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

    // Set before the first frame rather than in [init], which is asynchronous.
    // The rule is the same either way — nothing is connected yet, so only what
    // this phone is holding is listed — but installing it here means the
    // library is never briefly drawn unfiltered on launch.
    _applyVisibility();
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

  /// Every computer this phone is registered with, newest pairing first.
  ///
  /// A list rather than the single device this used to hold. The phone's music
  /// no longer has to live on one machine: a laptop and a desktop can each hold
  /// part of the library, each is paired separately, and every track knows
  /// which of them it came from — see [Track.originDeviceId].
  List<PairedDevice> _devices = const [];

  /// What each registered computer's connection looks like right now.
  ///
  /// Keyed by device id and held apart from [_devices] because it is not a
  /// property of the pairing: the pairing survives a flat battery, and this
  /// does not. Missing means "not yet asked", which reads as offline.
  final Map<String, LinkState> _links = {};

  /// The computer the sync controls act on.
  ///
  /// Syncing is a conversation with one library at a time — a progress bar that
  /// interleaved two computers would be describing nothing anybody could act
  /// on — so one of them is the one the Sync screen is about. Streaming is not
  /// like this and deliberately so: a song plays from whichever machine holds
  /// it, active or not.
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

  // ------------------------------------------------------------- the registry

  /// Every computer this phone is paired with.
  List<PairedDevice> get devices => _devices;

  /// How this phone stands with one registered computer.
  LinkState linkFor(String deviceId) =>
      _links[deviceId] ?? LinkState.offline;

  /// True when [deviceId] answered the last time we asked, and can therefore
  /// serve audio right now.
  bool isReachable(String deviceId) =>
      _links[deviceId] == LinkState.connected;

  /// How many registered computers are answering.
  int get connectedCount =>
      _devices.where((d) => isReachable(d.id)).length;

  PairedDevice? registeredDevice(String? id) {
    if (id == null) return null;
    for (final device in _devices) {
      if (device.id == id) return device;
    }
    return null;
  }

  /// The computer holding [track]'s audio, when this phone still knows it.
  ///
  /// Falls back to the active computer for rows stamped with nothing — a
  /// library synced before tracks carried an origin, on a phone whose migration
  /// found no paired server to backfill from. Better to try the one computer
  /// there is than to declare a song unreachable on a technicality.
  PairedDevice? deviceForTrack(Track track) =>
      registeredDevice(track.originDeviceId) ??
      (track.originDeviceId == null ? _server : null);

  /// Where [track] stands: here, streamable, or out of reach.
  ///
  /// The single answer the interface asks for. Every greyed-out row, every
  /// "reconnect to…" sentence and the library's own hidden/shown rule are this
  /// method read three different ways, which is what stops them from being able
  /// to disagree with each other.
  TrackStanding standingFor(Track track) {
    if (track.isPlayableOffline) return TrackStanding.here;

    final device = deviceForTrack(track);
    if (device == null) {
      // The audio belongs to a computer that has been disconnected since, or
      // to none this phone has ever heard of. Unreachable, and there is no
      // name to offer.
      return const TrackStanding(TrackAvailability.unavailable);
    }
    return TrackStanding(
      isReachable(device.id)
          ? TrackAvailability.streamable
          : TrackAvailability.unavailable,
      deviceName: device.name,
    );
  }

  /// A streaming URL for [track], or null when nothing can serve it.
  ///
  /// What the player's remote resolver is wired to. Null is the ordinary answer
  /// away from home and is treated as such: the player declines to start rather
  /// than stalling on a socket that will never open.
  Uri? streamUriFor(Track track) {
    final device = deviceForTrack(track);
    if (device == null || !isReachable(device.id)) return null;
    if (device.host == null || device.port == null) return null;
    return apiUri(
      device.baseUri(),
      ApiRoutes.trackAudio(track.id),
      token: device.token,
    );
  }

  // ------------------------------------------------------------- what is shown

  /// Whether the library lists songs this phone cannot currently play.
  ///
  /// Off by default. Everything reachable is listed either way — music on this
  /// phone, and music on a computer that is awake, which streams. What this
  /// adds is the rest: the songs on machines that are not around. They are
  /// worth having on screen and they are worth marking, but a list where four
  /// songs in five do nothing when tapped is a list you stop trusting, so it is
  /// asked for rather than assumed.
  bool get showHiddenTracks =>
      _db.getBoolSetting(SettingKeys.showHiddenTracks);

  void setShowHiddenTracks(bool value) {
    if (value == showHiddenTracks) return;
    _db.setBoolSetting(SettingKeys.showHiddenTracks, value);
    _applyVisibility();
    notifyListeners();
  }

  /// How many songs the library is currently keeping back.
  int get hiddenCount => _library.hiddenCount;

  /// Pushes the current rule down to the library.
  ///
  /// Called from every place the answer can move — a connection made or lost, a
  /// device paired or forgotten, a download finished, the switch flipped —
  /// rather than being recomputed inside the store, which has no way of knowing
  /// any of those things happened.
  void _applyVisibility() {
    _library.applyVisibility(
      isHidden: (track) => standingFor(track).isHidden,
      showHidden: showHiddenTracks,
    );
  }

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
            SyncEngine.tracksAtOtherQuality(_library.allTracks, profile),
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
    await loadDevices();
    // Applied before anything touches the network, so the first frame is
    // already the honest one: with nothing connected, the library on screen is
    // exactly what this phone is holding.
    _applyVisibility();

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

    if (_devices.isEmpty) return;

    // Every registered computer, not only the active one. Which of them are
    // awake decides what the library shows and what can be streamed, and a
    // phone that only ever asked about one of them would list the other's music
    // as unreachable while it sat answering on the same Wi‑Fi.
    await connectAll();
    // Any of them, not the active one. A phone next to the laptop while the
    // desktop sleeps has something to sync and something to stream, and gating
    // on whichever machine the Sync screen happens to be pointed at would leave
    // it doing neither.
    if (connectedCount == 0) return;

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
    if (run == null || _devices.isEmpty) return;

    // The whole library, not what is on screen. A paused run can be holding
    // songs the listings are currently hiding, and a queue rebuilt from the
    // visible list would quietly drop every one of them.
    final byId = {for (final track in _library.allTracks) track.id: track};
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

    _engine.beginRun();
    _stopping = false;
    // Re-grouped by computer rather than replayed against one of them: the
    // queue is a list of song ids and says nothing about where they live, and
    // between the interruption and now a computer may have gone to sleep or
    // woken up.
    await _downloadAcross(
      queue,
      completedBefore: run.completed,
      failuresBefore: run.failures,
      runTotal: run.total,
    );
  }

  /// Reads the registry off disk, tokens and all.
  ///
  /// Each row's token may be empty with the real one in the key store — and on
  /// a pairing made by an older build it is the other way round, which `reveal`
  /// also fixes on its way past.
  ///
  /// The first half of [init], and separate from it because it is the half that
  /// touches no network: after this the phone knows which computers it is
  /// registered with and what they are called, which is everything the library
  /// needs to describe where a song lives. Finding out which of them are awake
  /// comes afterwards and can take seconds.
  Future<void> loadDevices() async {
    final rows = _db.devices();
    final revealed = <PairedDevice>[];
    for (final row in rows) {
      final device = await _secrets.reveal(row);
      if (device != null) revealed.add(device);
    }
    _devices = revealed;

    // The active computer is the one last chosen, falling back to the most
    // recent pairing — which is what the setting held when there could only
    // ever be one, so an upgrading phone finds exactly the computer it had.
    _server = registeredDevice(_db.getSetting(SettingKeys.pairedServerId)) ??
        _devices.firstOrNull;
    if (_server != null) {
      _db.setSetting(SettingKeys.pairedServerId, _server!.id);
    }

    for (final device in _devices) {
      _links.putIfAbsent(device.id, () => LinkState.offline);
    }
    _link = _server == null ? LinkState.unpaired : LinkState.offline;
  }

  /// Locates the active computer and confirms it still knows this phone.
  Future<void> connect() async {
    final device = _server;
    if (device == null) {
      _link = LinkState.unpaired;
      notifyListeners();
      return;
    }
    await connectTo(device);
  }

  /// Checks on every registered computer, one after another.
  ///
  /// Sequential rather than concurrent, deliberately. Two of the three ways of
  /// finding a machine are a UDP broadcast and a sweep of the whole subnet, and
  /// running several of those at once on a phone's Wi‑Fi makes each of them
  /// slower and less reliable than doing them in turn.
  ///
  /// The active computer goes first, because it is the one a screen is most
  /// likely to be waiting on.
  Future<void> connectAll() async {
    final ordered = <PairedDevice>[
      ?_server,
      for (final device in _devices)
        if (device.id != _server?.id) device,
    ];
    for (final device in ordered) {
      await connectTo(device);
    }
  }

  /// Finds one registered computer and confirms the pairing still stands.
  ///
  /// Public because the devices list offers a per-computer "Check again", and
  /// because reconnecting to *the machine a greyed-out song is on* is the one
  /// action that unavailable row can offer.
  Future<void> connectTo(PairedDevice device) async {
    final isActive = device.id == _server?.id;
    _links[device.id] = LinkState.searching;
    if (isActive) {
      _link = LinkState.searching;
      _error = null;
    }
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
      _replaceDevice(updated);
      if (await _probe(updated)) return;
    }

    _setLink(device.id, LinkState.offline);
    _lastCheckedAt = DateTime.now();
    // A computer that has just gone quiet takes its songs out of the listings
    // with it, so the library has to be told before the frame this notifies.
    _applyVisibility();
    notifyListeners();
  }

  /// Records a computer's connection state, keeping the active device's mirror
  /// of it in step.
  void _setLink(String deviceId, LinkState state) {
    _links[deviceId] = state;
    if (deviceId == _server?.id) _link = state;
  }

  /// Puts an updated row back into the registry in place.
  void _replaceDevice(PairedDevice device) {
    _devices = [
      for (final existing in _devices)
        if (existing.id == device.id) device else existing,
    ];
    if (device.id == _server?.id) _server = device;
  }

  /// Writes the paired computer down, with its token kept wherever this
  /// platform keeps secrets.
  ///
  /// Always via this rather than `upsertDevice` directly: the row that reaches
  /// SQLite carries an empty token on Android, and a single call site that
  /// forgot would put the real one back.
  Future<void> _remember(PairedDevice device) async =>
      _db.upsertDevice(await _secrets.protect(device));

  /// Asks one computer whether it is there and still knows this phone.
  ///
  /// Returns true when it answered at all — including when it answered that the
  /// two builds are too far apart — because the caller's next move is to go
  /// hunting for the machine on the network, and a machine that replied has
  /// already been found.
  ///
  /// Version and compatibility are recorded for the *active* computer only.
  /// They drive a banner the Sync screen shows about the library being synced,
  /// and an out-of-date second computer has nothing to say on a screen that is
  /// not about it — the devices list marks it, and choosing it makes its
  /// verdict the one on show.
  Future<bool> _probe(PairedDevice device) async {
    final client = _clientFor(device);
    if (client == null) return false;
    final isActive = device.id == _server?.id;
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
        final seen = device.copyWith(
          lastSeen: DateTime.now(),
          name: status.deviceName,
        );
        await _remember(seen);
        _replaceDevice(seen);
        if (isActive) {
          _serverVersion = status.appVersion;
          _updateNeeded = verdict;
          _error = _incompatibilityMessage(verdict, status);
        }
        _setLink(device.id, LinkState.incompatible);
        _lastCheckedAt = DateTime.now();
        // Deliberately not treated as connected for streaming: a computer this
        // phone cannot agree a protocol with cannot be asked for audio either.
        _applyVisibility();
        notifyListeners();
        // Reachable and identified, so stop hunting for it on the network.
        return true;
      }

      // `libraryVersion` proves the pairing is still valid, which is what
      // actually matters before syncing.
      await client.libraryVersion();
      final seen = device.copyWith(lastSeen: DateTime.now());
      await _remember(seen);
      _replaceDevice(seen);
      if (isActive) {
        _updateNeeded = Compatibility.ok;
        _serverVersion = status.appVersion;
        _serverProtocol = status.protocolVersion;
      }
      _setLink(device.id, LinkState.connected);
      _lastCheckedAt = DateTime.now();
      // Its music can be streamed from this moment, so anything of its that the
      // library was hiding as unreachable is now simply hidden — and shown, if
      // the switch is on.
      _applyVisibility();
      notifyListeners();
      return true;
    } on LibraryClientException catch (error) {
      if (error.kind == ClientErrorKind.unauthorized && isActive) {
        _error = error.userMessage;
      }
      // A desktop new enough to gate but old enough not to advertise it will
      // answer 426 here rather than failing the status check.
      if (error.kind == ClientErrorKind.updateRequired) {
        if (isActive) {
          _error = error.userMessage;
          _updateNeeded = Compatibility.updateThisDevice;
        }
        _setLink(device.id, LinkState.incompatible);
        _lastCheckedAt = DateTime.now();
        _applyVisibility();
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
        'This phone is running Swayve $kAppVersion, which is too old for '
            '$named. Update the app on this phone to start syncing again.',
      Compatibility.updatePeer =>
        'The Swayve app on $named is too old for this phone. Update it on '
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

      // Added to the registry rather than replacing it. A phone used to be
      // allowed one computer and every other pairing was deleted here, which
      // meant connecting the laptop cost you the desktop — and, worse, cost you
      // the desktop's half of the library the next time a sync ran and read it
      // as deleted. Pairing again with a computer already in the list is an
      // update: the token is reissued and the old one stops working, which is
      // exactly what re-pairing is supposed to mean.
      await _remember(device);
      _devices = [
        device,
        for (final existing in _devices)
          if (existing.id != device.id) existing,
      ];
      _links[device.id] = LinkState.connected;

      // The computer just connected becomes the one the sync controls act on.
      // Somebody who has walked up to a machine and scanned its code is asking
      // about that machine.
      _db.setSetting(SettingKeys.pairedServerId, device.id);
      _server = device;
      _link = LinkState.connected;
      _busy = false;
      // Its library can be streamed from now, which changes what is hidden.
      _applyVisibility();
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

  /// Chooses which registered computer the sync controls act on.
  ///
  /// Changes nothing about what can be streamed or what is downloaded — those
  /// follow each song's own computer. It only decides whose library the Sync
  /// screen is describing.
  Future<void> setActiveDevice(String deviceId) async {
    final device = registeredDevice(deviceId);
    if (device == null || device.id == _server?.id) return;

    _server = device;
    _link = linkFor(device.id);
    _plan = null;
    _updateNeeded = Compatibility.ok;
    _serverVersion = '';
    _serverProtocol = 1;
    _error = null;
    _db.setSetting(SettingKeys.pairedServerId, device.id);
    notifyListeners();

    // The version and protocol above were just forgotten because they belonged
    // to the other computer, and everything that reads them needs this one's.
    if (_link != LinkState.connected) await connectTo(device);
  }

  /// Forgets one registered computer.
  ///
  /// Its downloaded songs stay and keep playing — they are files on this phone
  /// and nothing about a pairing changes that. What is lost is the ability to
  /// stream or fetch anything it holds and has not sent yet, and those rows go
  /// straight to unreachable, which is what they now are.
  Future<void> unpairDevice(String deviceId) async {
    _db.deleteDevice(deviceId);
    await _secrets.forget(deviceId);
    _devices = [
      for (final device in _devices)
        if (device.id != deviceId) device,
    ];
    _links.remove(deviceId);

    if (_server?.id == deviceId) {
      _server = _devices.firstOrNull;
      _plan = null;
      _updateNeeded = Compatibility.ok;
      _serverVersion = '';
      _serverProtocol = 1;
      if (_server == null) {
        _db.deleteSetting(SettingKeys.pairedServerId);
        _link = LinkState.unpaired;
      } else {
        _db.setSetting(SettingKeys.pairedServerId, _server!.id);
        _link = linkFor(_server!.id);
      }
    }

    _applyVisibility();
    notifyListeners();
  }

  /// Forgets the active computer. What the Sync screen's "Disconnect" does.
  Future<void> unpair() async {
    final device = _server;
    if (device == null) return;
    await unpairDevice(device.id);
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

  /// Asks every connected computer what's changed and, optionally, starts
  /// pulling it.
  ///
  /// All of them, not only the active one. Each holds its own part of the
  /// library and each answers about its own rows — that scoping is what
  /// [SyncEngine.refreshMetadata]'s `deviceId` exists for — so a check that
  /// visited one machine would leave the other's songs describing whatever they
  /// looked like the last time it was asked.
  ///
  /// A computer that is asleep is skipped in silence. That is the ordinary
  /// state of a machine a phone is not currently near, and reporting it as a
  /// failed sync would put an alarm on the screen every time somebody left the
  /// house.
  Future<void> refresh({bool autoDownload = false}) async {
    if (_devices.isEmpty) return;

    await connectAll();
    final reachable =
        _devices.where((device) => isReachable(device.id)).toList();
    if (reachable.isEmpty) return;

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

    final missing = <Track>[];
    final orphaned = <Track>[];
    var activeVersion = 0;

    try {
      // Before any library is read, not after. A computer's answer is
      // authoritative about likes, so anything this phone still owes has to
      // arrive first — otherwise the merge spends its time defending a like
      // against a reply that would have contained it.
      await _flushLikes();

      for (final device in reachable) {
        final client = _clientFor(device);
        if (client == null) continue;
        try {
          final plan = await _engine.refreshMetadata(
            client,
            profile: downloadProfile,
            deviceId: device.id,
            // See `_syncArtistProfiles`: with two libraries in one table,
            // "this computer has never heard of that artist" is not evidence
            // that the profile should go.
            pruneArtistProfiles: _devices.length == 1,
          );
          if (device.id == _server?.id) activeVersion = plan.libraryVersion;
          orphaned.addAll(plan.orphaned);
        } finally {
          client.close();
        }
      }

      // Read once, at the end, rather than unioning each pass's answer. Every
      // refresh recomputes it over the whole table, so the last one already
      // describes every computer — and concatenating them would list the songs
      // of the first computer once per computer.
      missing.addAll(
        _library.allTracks.where((t) => t.syncState != SyncState.downloaded),
      );
      // Album order, the same order the engine's own plan came back in, so a
      // sync fetches a record at a time rather than jumping about the library.
      missing.sort((a, b) {
        final byAlbum = a.albumKey.compareTo(b.albumKey);
        if (byAlbum != 0) return byAlbum;
        return (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0);
      });

      _plan = SyncPlan(
        missing: missing,
        orphaned: orphaned,
        libraryVersion: activeVersion,
        otherQuality:
            SyncEngine.tracksAtOtherQuality(_library.allTracks, downloadProfile),
      );
      _lastCheckedAt = DateTime.now();
      _sync = SyncStatus(phase: SyncPhase.idle, total: missing.length);
      _applyVisibility();
      notifyListeners();

      if (autoDownload && missing.isNotEmpty) {
        await _downloadAcross(missing);
        return;
      }
    } on LibraryClientException catch (error) {
      _error = error.userMessage;
      _sync = SyncStatus(phase: SyncPhase.failed, message: error.userMessage);
    } catch (error) {
      _error = 'Could not read the library: $error';
      _sync = SyncStatus(phase: SyncPhase.failed, message: _error);
    } finally {
      _busy = false;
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
    if (tracks.isEmpty || _devices.isEmpty) return;

    _engine.beginRun();
    _stopping = false;
    await _downloadAcross(tracks);
  }

  /// Fetches [tracks] from whichever computers hold them.
  ///
  /// One pass per computer, in sequence, reported as a single run: the count
  /// people watch is "how many songs am I still waiting for", and splitting it
  /// into two progress bars because the music happens to live on two machines
  /// would be an interface describing its own plumbing.
  ///
  /// Each pass is handed the ids of everything the later passes will fetch, so
  /// the queue written to disk always describes the whole job. A phone closed
  /// half way through comes back knowing about both halves.
  ///
  /// Songs whose computer is asleep are not attempted and not counted as
  /// failures. They stay exactly where they were — listed, unavailable, and
  /// offered again the next time that machine is around.
  Future<void> _downloadAcross(
    List<Track> tracks, {
    int completedBefore = 0,
    int failuresBefore = 0,
    int? runTotal,
  }) async {
    await connectAll();

    // Grouped in the order the songs were handed over, so an album that lives
    // on one computer is still fetched as an album.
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
      // Nothing here can be fetched from anywhere. Say which of the two reasons
      // it is: a computer that is out of date needs a different action from one
      // that is simply asleep, and telling somebody to check their Wi‑Fi when
      // the app needs updating sends them hunting for a fault that isn't there.
      _error = _link == LinkState.incompatible
          ? _error
          : unreachable.length == tracks.length && tracks.length > 1
              ? 'None of these songs can be fetched right now — the computers '
                  'holding them are not answering.'
              : "Can't reach the computer holding this music right now.";
      notifyListeners();
      return;
    }

    final passes = byDevice.entries.toList();
    var completed = completedBefore;
    var failures = failuresBefore;
    // Everything this run is responsible for, so no pass can free up space by
    // deleting what another pass fetched.
    final wholeRun = {for (final track in tracks) track.id};
    // Everything about to be attempted, so the total is the job rather than
    // whichever share of it is in flight.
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
        // Stopped by hand, or given up on. Either way the remaining passes are
        // not started — the queue on disk still holds them, and continuing is
        // what "Resume" is for.
        return;
      }
    }
  }

  /// Runs one computer's share of a transfer.
  ///
  /// Returns the status the engine finished on, or null when the pass never
  /// started — cancelled before the first byte, or refused by the storage
  /// budget. The caller uses it to decide whether the *next* computer's share
  /// should be attempted at all.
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
    // A stop pressed while the library was being checked is a stop. Starting
    // the transfers anyway is exactly the behaviour that made the button feel
    // ignored.
    if (_engine.isCancelled) {
      _stopping = false;
      notifyListeners();
      return null;
    }

    _busy = true;
    notifyListeners();
    try {
      if (!await _makeRoomFor(tracks, alsoKeep: alsoKeep)) {
        // The budget says no and nothing may be removed to change that. Better
        // to say so before an hour of transfers than to fill the phone and
        // fail on the last song.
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
          _publishActivity(status);
          notifyListeners();
        },
      );
      // Recompute what's left so the badge and the sync screen agree.
      _plan = SyncPlan(
        missing: _library.allTracks
            .where((t) => t.syncState != SyncState.downloaded)
            .toList(),
        orphaned: _plan?.orphaned ?? const [],
        libraryVersion: _plan?.libraryVersion ?? 0,
        otherQuality: SyncEngine.tracksAtOtherQuality(
          _library.allTracks,
          downloadProfile,
        ),
      );
      // Songs that have just arrived are no longer hidden, whatever the switch
      // says — they are on this device now.
      _applyVisibility();
      return status;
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
  ///
  /// [alsoKeep] names songs that are not part of *this* pass but belong to the
  /// same run — the shares still to be fetched from the other computers, and
  /// the ones already fetched from them. Without it, a run that spans two
  /// machines and is up against the budget would let the second pass evict what
  /// the first had just brought over, and the sync would spend the evening
  /// downloading the same library round and round.
  Future<bool> _makeRoomFor(
    List<Track> tracks, {
    Set<String> alsoKeep = const {},
  }) async {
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
    final keep = {for (final track in tracks) track.id, ...alsoKeep};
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
        _library.allTracks.where((t) => t.syncState == SyncState.failed).toList();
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
      missing: _library.allTracks
          .where((t) => t.syncState != SyncState.downloaded)
          .toList(),
      orphaned: _plan?.orphaned ?? const [],
      libraryVersion: _plan?.libraryVersion ?? 0,
      otherQuality:
          SyncEngine.tracksAtOtherQuality(_library.allTracks, downloadProfile),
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
