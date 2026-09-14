import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/audio/sync_profile.dart';
import '../core/database/app_database.dart';
import '../core/models/device.dart';
import '../core/models/invite.dart';
import '../core/models/music_library.dart';
import '../core/models/sync_status.dart';
import '../core/models/track.dart';
import '../core/models/track_availability.dart';
import '../core/networking/discovery.dart';
import '../core/networking/protocol.dart';
import '../core/plugins/plugin_catalog.dart';
import '../core/plugins/plugin_downloader.dart';
import '../core/services/app_paths.dart';
import '../core/services/background_time.dart';
import '../core/services/device_identity.dart';
import '../core/services/library_store.dart';
import '../core/services/sync_activity.dart';
import '../core/sync/remote_library_connections.dart';
import 'storage/storage_manager.dart';
import 'sync/sync_run.dart';

/// Drives the phone side: staying paired, noticing new music, and pulling it
/// down.
///
/// Everything here is best-effort. The library and player must keep working
/// with no computer in sight, so connection failures only ever change a status
/// banner — never the ability to play what's already downloaded.
///
/// A thin wrapper now, over [RemoteLibraryConnections] — the device-count-
/// agnostic half of what used to be all of this class, and now shared with
/// `DesktopController`, which can be a client of somebody else's library at
/// the same time as it hosts its own. What stays here is what is genuinely a
/// phone's own: background-time bookkeeping, the Lock Screen activity,
/// plugin libraries, and the composed list of everything this phone can play
/// from — computers and plugins together. Every method and getter below kept
/// its exact old signature, so nothing that already calls a `MobileController`
/// has to change.
class MobileController extends ChangeNotifier {
  MobileController({
    required AppDatabase database,
    required LibraryStore library,
    required AppPaths paths,
    required DeviceIdentity identity,
    PluginCatalog? plugins,
    PluginDownloader? pluginDownloader,
  }) : _db = database,
       _library = library,
       _plugins = plugins,
       _pluginDownloader = pluginDownloader,
       storage = StorageManager(
         database: database,
         library: library,
         paths: paths,
       ) {
    _remote = RemoteLibraryConnections(
      database: database,
      library: library,
      paths: paths,
      identity: identity,
      storage: storage,
      onLibraryVisibilityChanged: _applyVisibility,
    );
    _remote.addListener(_onRemoteChanged);

    // Wired here rather than where the app is assembled, so the outbox is
    // attached by the same object that owns the connection to the computer.
    // The desktop's controller claims the same hook for its own purpose; a
    // screen calls `LibraryStore.setLiked` and never has to know which of the
    // two it is running under.
    library.likeSink = _remote.publishLike;

    // A plugin is a library, and this is the object that composes the list of
    // them — so a plugin that finishes starting up, or one whose catalogue has
    // just arrived, changes `libraries` and has no way to say so. Without this
    // it told nobody: the library it publishes did not appear on screen until
    // something unrelated forced a rebuild, which in practice meant connecting
    // a computer or typing a search. Both worked for reasons that had nothing
    // to do with plugins, which is exactly why it looked like a rendering bug.
    _plugins?.addListener(_onPluginsChanged);

    // Set before the first frame rather than in [init], which is asynchronous.
    // The rule is the same either way — nothing is connected yet, so only what
    // this phone is holding is listed — but installing it here means the
    // library is never briefly drawn unfiltered on launch.
    _applyVisibility();
  }

  final AppDatabase _db;
  final LibraryStore _library;
  late final RemoteLibraryConnections _remote;

  /// The shared connections engine this wraps — the device list, pairing,
  /// streaming and sync mechanics. Needed by `libraries_screen.dart`'s
  /// hide/show resolution, which reads the same class off `DesktopController`
  /// when there is no phone at all.
  RemoteLibraryConnections get remote => _remote;

  /// The installed plugins, seen as libraries.
  ///
  /// Optional so that every test building a controller without one keeps
  /// working, and so that the desktop — which has no `MobileController` at all
  /// — is not the only shape this class can be missing something in. Null
  /// reads as "no plugins", which is what the overwhelming majority of installs
  /// are.
  final PluginCatalog? _plugins;

  /// Fetches a plugin's audio onto this phone. Null when there is no
  /// catalogue to fetch from.
  final PluginDownloader? _pluginDownloader;

  /// The size limit on downloaded music, and what it removes to hold it.
  ///
  /// Public for the same reason the desktop's transcoder is: settings reads
  /// and writes it directly, and mirroring a dozen getters through here would
  /// only hide where the state lives.
  final StorageManager storage;

  /// The sync's progress where it can be seen without opening the app.
  ///
  /// A no-op on everything except an iPhone new enough for Live Activities,
  /// and on iPhones where the widget extension did not survive sideloading —
  /// so nothing here is conditional and nothing here can fail a sync.
  final SyncActivity _activity = SyncActivity();

  /// Holds the app awake for the few seconds after it is backgrounded, and
  /// tells us when iOS wants them back.
  late final BackgroundTime _backgroundTime = BackgroundTime(
    onExpiring: _pauseForBackground,
  );

  bool _pausedByBackground = false;

  /// A plugin download's own failure, kept apart from the shared connections'
  /// own `error` because the two run concurrently in [downloadTracks] and
  /// neither should silently overwrite the other mid-flight. Read together by
  /// [error].
  String? _pluginError;

  // ------------------------------------------------------------------ state

  PairedDevice? get server => _remote.primaryDevice;
  LinkState get link => _remote.link;
  SyncStatus get syncStatus => _remote.syncStatus;
  SyncPlan? get plan => _remote.plan;
  String? get error => _pluginError ?? _remote.error;
  bool get isBusy => _remote.isBusy;
  bool get isPaired => _remote.isPaired;
  DateTime? get lastCheckedAt => _remote.lastCheckedAt;

  // ------------------------------------------------------------- the registry

  /// Every computer this phone is paired with.
  List<PairedDevice> get devices => _remote.devices;

  /// How this phone stands with one registered computer.
  LinkState linkFor(String deviceId) => _remote.linkFor(deviceId);

  /// True when [deviceId] answered the last time we asked, and can therefore
  /// serve audio right now.
  bool isReachable(String deviceId) => _remote.isReachable(deviceId);

  /// How many registered computers are answering.
  int get connectedCount => _remote.connectedCount;

  PairedDevice? registeredDevice(String? id) => _remote.registeredDevice(id);

  // ------------------------------------------------------------- the libraries

  /// Every source of music this player can currently reach for, this phone
  /// included.
  ///
  /// The list Explore is built from, and the one place the product's own idea
  /// of a "library" is assembled. This phone comes first, then the paired
  /// computers, then the plugins — the order is how close the music is to the
  /// person holding the device.
  List<MusicLibrary> get libraries => [
    thisDeviceLibrary,
    for (final device in _remote.devices) libraryForDevice(device),
    ...?_plugins?.libraries,
  ];

  /// The phone's own downloaded music, as a library.
  MusicLibrary get thisDeviceLibrary => MusicLibrary.onThisDevice(
    name: _remote.identity.name,
    trackCount: _library.downloadedCount,
  );

  /// One registered computer, seen as a library.
  MusicLibrary libraryForDevice(PairedDevice device) =>
      _remote.libraryForDevice(device);

  /// Which library holds [track], including this phone when it has the file.
  MusicLibrary? libraryFor(Track track) {
    if (track.isPlayableOffline) return thisDeviceLibrary;
    final pluginId = track.pluginId;
    if (pluginId != null) {
      final origin = Track.originForPlugin(pluginId);
      for (final library in _plugins?.libraries ?? const <MusicLibrary>[]) {
        if (library.id == origin) return library;
      }
      return null;
    }
    final device = deviceForTrack(track);
    return device == null ? null : libraryForDevice(device);
  }

  /// The libraries whose music is currently being listed.
  List<MusicLibrary> get visibleLibraries =>
      libraries.where((l) => !l.hidden).toList();

  /// The libraries somebody has tidied out of the way.
  List<MusicLibrary> get hiddenLibraries =>
      libraries.where((l) => l.hidden).toList();

  /// Whether [track]'s music is being kept out of the lists by choice.
  bool _isHiddenLibraryTrack(Track track) => _remote.isHiddenLibraryTrack(track);

  /// Hides a library's music, or puts it back.
  Future<void> setLibraryHidden(String deviceId, bool hidden) =>
      _remote.setLibraryHidden(deviceId, hidden);

  /// How many songs this player can play right now, from anywhere.
  int get availableTrackCount => _library.allTracks
      .where((t) => !_isHiddenLibraryTrack(t) && standingFor(t).isPlayable)
      .length;

  /// How many separate libraries are currently answering, this phone aside.
  int get connectedLibraryCount =>
      _remote.devices.where((d) => !d.hidden && isReachable(d.id)).length;

  /// How many libraries this player can reach right now, this phone included.
  int get reachableLibraryCount => connectedLibraryCount + 1;

  /// Whether a copy of [track] may be taken onto this phone.
  bool canDownload(Track track) {
    if (track.isPlayableOffline) return false;
    if (track.isPluginTrack) {
      // The same three questions, asked of a plugin. It has to be running —
      // which is this kind of library's whole notion of reachable, there being
      // no machine to be asleep — and its manifest has to permit copies.
      final plugin = _plugins?.pluginFor(track);
      return plugin != null && plugin.isDownloadable;
    }
    return _remote.canDownload(track);
  }

  /// The computer holding [track]'s audio, when this phone still knows it.
  PairedDevice? deviceForTrack(Track track) => _remote.deviceForTrack(track);

  /// Where [track] stands: here, streamable, or out of reach.
  TrackStanding standingFor(Track track) {
    if (track.isPlayableOffline) return TrackStanding.here;

    if (track.isPluginTrack) {
      final plugin = _plugins?.pluginFor(track);
      if (plugin == null) {
        return const TrackStanding(TrackAvailability.unavailable);
      }
      return TrackStanding(
        plugin.isStreamable
            ? TrackAvailability.streamable
            : TrackAvailability.unavailable,
        deviceName: plugin.name,
      );
    }

    return _remote.standingFor(track);
  }

  /// A streaming URL for [track], or null when nothing can serve it.
  Uri? streamUriFor(Track track) => _remote.streamUriFor(track);

  // ------------------------------------------------------------- what is shown

  /// Whether the library lists songs this phone cannot currently play.
  bool get showHiddenTracks => _db.getBoolSetting(SettingKeys.showHiddenTracks);

  void setShowHiddenTracks(bool value) {
    if (value == showHiddenTracks) return;
    _db.setBoolSetting(SettingKeys.showHiddenTracks, value);
    _applyVisibility();
    notifyListeners();
  }

  /// How many songs the library is currently keeping back.
  int get hiddenCount => _library.hiddenCount;

  /// Pushes the current rule down to the library.
  void _applyVisibility() {
    _library.applyVisibility(
      isHidden: (track) => standingFor(track).isHidden,
      isExcluded: _isHiddenLibraryTrack,
      showHidden: showHiddenTracks,
    );
  }

  /// Which half of the pair has to be updated before syncing can resume.
  Compatibility get updateNeeded => _remote.updateNeeded;

  /// The desktop's advertised version, when it has told us.
  String get serverVersion => _remote.serverVersion;

  /// True from the moment Stop is pressed until the transfer has actually let
  /// go.
  bool get isStopping => _remote.isStopping;

  /// An earlier sync that did not finish, still holding its place in the
  /// queue.
  SyncRun? get pausedRun => _remote.pausedRun;

  /// How many songs an interrupted run still has to fetch.
  int get pausedRemaining => _remote.pausedRemaining;

  bool get autoSync => _remote.autoSync;

  /// Whether this phone has been asked how it wants to sync.
  bool get hasChosenSyncSetup => _remote.hasChosenSyncSetup;

  void markSyncSetupDone() => _remote.markSyncSetupDone();

  /// How much of each song this phone asks for.
  SyncProfile get downloadProfile => _remote.downloadProfile;

  /// Downloaded songs that came over at some other quality.
  List<Track> get atOtherQuality => _remote.atOtherQuality;

  /// Changes the quality future downloads arrive at.
  void setDownloadProfile(SyncProfile profile) =>
      _remote.setDownloadProfile(profile);

  /// Fetches everything already downloaded again, at the current quality.
  Future<void> redownloadAtCurrentQuality() =>
      _remote.redownloadAtCurrentQuality();

  DateTime? get lastSyncAt => _remote.lastSyncAt;

  int get pendingCount => _remote.pendingCount;

  /// This phone's own id and name.
  DeviceIdentity get identity => _remote.identity;

  /// Renames this phone.
  Future<void> rename(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == identity.name) return;
    await DeviceIdentity.rename(_db, trimmed);
    _remote.identity = DeviceIdentity(id: identity.id, name: trimmed);
    notifyListeners();
  }

  // ------------------------------------------------------------- lifecycle

  Future<void> init() async {
    _library.reload();
    // Also seeds `syncStatus` from any run left interrupted last time — see
    // `RemoteLibraryConnections.loadDevices` — so a phone reopened mid-way
    // through a large sync says "431 of 700, paused" on its first frame rather
    // than showing an idle screen that suddenly turns into a running one.
    await loadDevices();
    // Applied before anything touches the network, so the first frame is
    // already the honest one: with nothing connected, the library on screen is
    // exactly what this phone is holding.
    _applyVisibility();

    final interrupted = pausedRun;
    if (interrupted == null) {
      // No queue left, so any Lock Screen card still offering to continue one
      // is a leftover from a run the phone killed the app in the middle of.
      _activity.hide();
    }
    notifyListeners();

    if (devices.isEmpty) return;

    // Every registered computer, not only the active one.
    await connectAll();
    if (connectedCount == 0) return;

    // An unfinished run comes first and is continued as it stands.
    if (interrupted != null && autoSync) {
      await _remote.flushLikes();
      await resumeSync();
      return;
    }

    await refresh(autoDownload: autoSync && interrupted == null);
  }

  // ------------------------------------------------------------- app moving

  /// Called when the app leaves the foreground.
  void handleBackgrounded({required bool keepRunning}) {
    if (!syncStatus.isRunning || keepRunning) return;

    unawaited(
      _backgroundTime.hold().then((held) {
        if (held) return;
        _pauseForBackground();
      }),
    );

    notifyListeners();
  }

  /// Stops the run and says so on the Lock Screen, in that order.
  ///
  /// Silent rather than [cancelSync]: the process itself is about to be
  /// suspended, nobody pressed Stop, and the interface must not say
  /// "Stopping…" for a pause it never asked for.
  void _pauseForBackground() {
    if (!syncStatus.isRunning) return;
    _pausedByBackground = true;
    _remote.cancelSilently();
    _activity.showPaused(
      completed: syncStatus.completed,
      total: syncStatus.total,
    );
    notifyListeners();
  }

  /// Called when the app comes back to the foreground.
  Future<void> handleForegrounded() async {
    await _backgroundTime.release();

    if (!_pausedByBackground) return;
    _pausedByBackground = false;
    if (!autoSync || pausedRun == null) return;
    await resumeSync();
  }

  /// Continues an interrupted run from where it stopped.
  Future<void> resumeSync() => _remote.resumeSync();

  /// Reads the registry off disk, tokens and all.
  Future<void> loadDevices() => _remote.loadDevices();

  /// Locates the active computer and confirms it still knows this phone.
  Future<void> connect() => _remote.connect();

  /// Checks on every registered computer, one after another.
  Future<void> connectAll() => _remote.connectAll();

  /// Finds one registered computer and confirms the pairing still stands.
  Future<void> connectTo(PairedDevice device) => _remote.connectTo(device);

  // ---------------------------------------------------------------- pairing

  Future<bool> pairWith(PairingPayload payload) => _remote.pairWith(payload);

  Future<bool> pairManually({
    required String host,
    required int port,
    required String code,
  }) => _remote.pairManually(host: host, port: port, code: code);

  // ----------------------------------------------------------------- invites

  Future<InvitePreview?> previewInvite(InvitePayload payload) =>
      _remote.previewInvite(payload);

  Future<bool> redeemInvite(InvitePayload payload) =>
      _remote.redeemInvite(payload);

  /// Finds computers on this network, broadcasting first and sweeping the
  /// subnet only if that turns up nothing.
  Future<List<DiscoveredServer>> discoverComputers() =>
      _remote.discoverComputers();

  /// Chooses which registered computer the sync controls act on.
  Future<void> setActiveDevice(String deviceId) =>
      _remote.setActiveDevice(deviceId);

  /// Forgets one registered computer.
  Future<void> unpairDevice(String deviceId) => _remote.unpairDevice(deviceId);

  /// Forgets the active computer. What the Sync screen's "Disconnect" does.
  Future<void> unpair() => _remote.unpair();

  // ------------------------------------------------------------------ likes

  /// How many likes this phone is still holding on the computer's behalf.
  int get undeliveredLikes => _remote.undeliveredLikes;

  // ------------------------------------------------------------------- sync

  /// Asks every connected computer what's changed and, optionally, starts
  /// pulling it.
  Future<void> refresh({bool autoDownload = false}) =>
      _remote.refresh(autoDownload: autoDownload);

  /// Downloads everything currently missing.
  Future<void> syncAll() => _remote.syncAll();

  /// Downloads a specific selection — one song, or a whole album.
  ///
  /// The one entry point every download affordance in the app already calls,
  /// which is why the split between a paired computer's music and a plugin's
  /// happens here rather than at the twenty places that ask. A selection may
  /// legitimately contain both — Liked Songs is exactly that — so it is a
  /// partition, not a branch.
  Future<void> downloadTracks(List<Track> tracks) async {
    if (tracks.isEmpty) return;

    final fromPlugins = <Track>[];
    final fromComputers = <Track>[];
    for (final track in tracks) {
      (track.isPluginTrack ? fromPlugins : fromComputers).add(track);
    }

    // Started first and not awaited alongside the sync run, because the two are
    // different machines' bandwidth and there is no reason for one to wait on
    // the other.
    final plugins = fromPlugins.isEmpty || _pluginDownloader == null
        ? null
        : _downloadFromPlugins(fromPlugins);

    if (fromComputers.isNotEmpty) {
      await _remote.downloadTracks(fromComputers);
    }
    await plugins;
  }

  /// Fetches the plugin half of a selection.
  Future<void> _downloadFromPlugins(List<Track> tracks) async {
    final downloader = _pluginDownloader;
    if (downloader == null) return;
    await downloader.download(tracks);
    final failure = downloader.lastError;
    if (failure != null) _pluginError = failure;
    _applyVisibility();
    notifyListeners();
  }

  void cancelSync() => _remote.cancelSync();

  void forgetPausedRun() => _remote.forgetPausedRun();

  Future<int> freeUpSpace() => _remote.freeUpSpace();

  void setStorageBudget(int? bytes) => _remote.setStorageBudget(bytes);

  void setAutoFreeSpace(bool value) => _remote.setAutoFreeSpace(value);

  /// Retries songs whose last transfer failed.
  Future<void> retryFailed() => _remote.retryFailed();

  Future<int> freeUpOrphaned() => _remote.freeUpOrphaned();

  /// Deletes every downloaded file on this phone.
  Future<int> removeAllDownloads() => _remote.removeAllDownloads();

  /// Deletes the audio for [tracks] and answers with the bytes reclaimed.
  Future<int> removeDownloads(List<Track> tracks) =>
      _remote.removeDownloads(tracks);

  /// Everything downloaded from one library.
  List<Track> downloadsFrom(String libraryId) => _remote.downloadsFrom(libraryId);

  /// Whether deleting [track]'s audio would be hard to undo.
  bool isStranded(Track track) => _remote.isStranded(track);

  /// How many of [tracks] could not be fetched back after being deleted.
  int strandedBy(List<Track> tracks) => _remote.strandedBy(tracks);

  /// The bytes [tracks] are holding on this phone.
  int heldBytes(List<Track> tracks) => _remote.heldBytes(tracks);

  void setAutoSync(bool value) => _remote.setAutoSync(value);

  void clearError() {
    _pluginError = null;
    _remote.clearError();
  }

  /// Convenience for the "download this album" button.
  List<Track> undownloaded(Iterable<Track> tracks) =>
      _remote.undownloaded(tracks);

  /// The port the phone should assume when a user types only an IP address.
  static int get defaultPort => kDefaultServerPort;

  /// What the plugins looked like the last time this passed the news on.
  String? _pluginsWere;

  /// Passes a plugin change on, but only when it is one this object's readers
  /// can see. See the extended note this used to carry in the pre-extraction
  /// version of this file: `PluginCatalog` notifies far more often than its
  /// libraries actually change, and forwarding every one of those stutters
  /// the track list.
  void _onPluginsChanged() {
    final now = _plugins?.librariesSignature;
    if (now == _pluginsWere) return;
    _pluginsWere = now;
    notifyListeners();
  }

  void _onRemoteChanged() => notifyListeners();

  @override
  void dispose() {
    // Detached before this stops being able to notify. A listener left on the
    // catalogue would call `notifyListeners` on a disposed notifier the next
    // time a plugin did anything, which throws.
    _plugins?.removeListener(_onPluginsChanged);
    _remote.removeListener(_onRemoteChanged);
    _remote.dispose();
    super.dispose();
  }
}
