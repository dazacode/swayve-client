import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/app_info.dart';
import '../core/audio/sync_profile.dart';
import '../core/database/app_database.dart';
import '../core/diagnostics/log.dart';
import '../core/diagnostics/log_event.dart';
import '../core/models/device.dart';
import '../core/models/invite.dart';
import '../core/models/music_library.dart';
import '../core/models/sync_status.dart';
import '../core/models/track.dart';
import '../core/models/track_availability.dart';
import '../core/networking/discovery.dart';
import '../core/networking/protocol.dart';
import '../core/networking/subnet_scanner.dart';
import '../core/plugins/plugin_catalog.dart';
import '../core/plugins/plugin_downloader.dart';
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
    PluginCatalog? plugins,
    PluginDownloader? pluginDownloader,
  }) : _db = database,
       _library = library,
       _identity = identity,
       _plugins = plugins,
       _pluginDownloader = pluginDownloader,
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
  DeviceIdentity _identity;
  final SyncEngine _engine;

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
  late final BackgroundTime _backgroundTime = BackgroundTime(
    onExpiring: _pauseForBackground,
  );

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

  /// What each registered library last said it speaks.
  ///
  /// Per library rather than the single scalar this used to be, because likes
  /// are delivered to whichever library holds the song — so the question "can
  /// this peer keep a like" has to be answerable about any of them, not only
  /// the one the Sync screen happens to be about. Missing means the oldest
  /// protocol there has ever been, which is the safe reading: it means "do not
  /// try", and a like stays in the outbox instead of being posted at a wall.
  final Map<String, int> _protocols = {};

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

  /// Every source of music this player can currently reach for, this phone
  /// included.
  ///
  /// The list Explore is built from, and the one place the product's own idea
  /// of a "library" is assembled. It is derived rather than stored: three of
  /// each entry's fields come off the devices table, one is counted out of the
  /// mirror, and the link state is true only until somebody leaves the house.
  ///
  /// This phone comes first and always exists, because it is the only entry
  /// that cannot be taken away — and because a list of sources that omits the
  /// music you are actually holding describes the wrong product.
  /// This phone, then the computers, then the plugins.
  ///
  /// The plugins come last for the same reason this phone comes first: the
  /// order is how close the music is to the person holding the device. What is
  /// on the phone plays with everything switched off, what is on a computer in
  /// the house plays over the network, and what is behind a plugin is out on
  /// the internet somewhere. Nothing else about them differs — they are
  /// [MusicLibrary]s like the others and every screen treats them as such.
  List<MusicLibrary> get libraries => [
    thisDeviceLibrary,
    for (final device in _devices) libraryForDevice(device),
    ...?_plugins?.libraries,
  ];

  /// The phone's own downloaded music, as a library.
  MusicLibrary get thisDeviceLibrary => MusicLibrary.onThisDevice(
    name: _identity.name,
    trackCount: _library.downloadedCount,
  );

  /// One registered computer, seen as a library.
  ///
  /// The count prefers what the computer itself said over what the mirror
  /// holds, and falls back to the mirror when it has said nothing yet. A
  /// library part-way through its first sync would otherwise advertise the
  /// fraction that had arrived.
  MusicLibrary libraryForDevice(PairedDevice device) {
    // Counted only when the library has never said how big it is. The walk is
    // over the whole track table and this method is called per row on screens
    // that name a song's source, so doing it unconditionally cost a full pass
    // per row per rebuild to produce a number that was then thrown away.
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

  /// Which library holds [track], including this phone when it has the file.
  ///
  /// Answers the question a row asks — "where is this from" — with one object
  /// rather than making every call site pair a device lookup with a check on
  /// the sync state.
  MusicLibrary? libraryFor(Track track) {
    if (track.isPlayableOffline) return thisDeviceLibrary;
    final pluginId = track.pluginId;
    if (pluginId != null) {
      final origin = Track.originForPlugin(pluginId);
      for (final library in _plugins?.libraries ?? const <MusicLibrary>[]) {
        if (library.id == origin) return library;
      }
      // A song from a plugin that has since been switched off. Null is the
      // same answer a song from a forgotten computer gets, and the interface
      // already has a word for it.
      return null;
    }
    final device = deviceForTrack(track);
    return device == null ? null : libraryForDevice(device);
  }

  /// The libraries whose music is currently being listed.
  ///
  /// This phone is always among them; it is the one source there is no sense
  /// in hiding, and nothing offers to.
  List<MusicLibrary> get visibleLibraries =>
      libraries.where((l) => !l.hidden).toList();

  /// The libraries somebody has tidied out of the way.
  ///
  /// Kept as a list rather than a count because they have to stay reachable in
  /// the interface: a library that could be hidden and then not found again
  /// would be a pairing quietly lost, which is the one thing this must never
  /// feel like.
  List<MusicLibrary> get hiddenLibraries =>
      libraries.where((l) => l.hidden).toList();

  /// Whether [track]'s music is being kept out of the lists by choice.
  ///
  /// Deliberately not part of [standingFor]. That method answers whether a song
  /// can be played, and a hidden library's songs can — they stream, and the
  /// ones already downloaded play with everything switched off. Folding hiding
  /// into it would grey out music that works.
  bool _isHiddenLibraryTrack(Track track) {
    final origin = track.originDeviceId;
    if (origin == null) return false;
    return registeredDevice(origin)?.hidden ?? false;
  }

  /// Hides a library's music, or puts it back.
  ///
  /// Cheap and instantly reversible, which is why nothing here asks for
  /// confirmation: it writes one flag, re-derives the listings, and every song
  /// it took out of them is still on its machine and still on this phone.
  Future<void> setLibraryHidden(String deviceId, bool hidden) async {
    final device = registeredDevice(deviceId);
    if (device == null || device.hidden == hidden) return;

    _db.setDeviceHidden(deviceId, hidden);
    _replaceDevice(device.copyWith(hidden: hidden));
    _applyVisibility();
    notifyListeners();
  }

  /// How many songs this player can play right now, from anywhere.
  ///
  /// The honest version of what used to be said as a count of what was
  /// missing. It is a statement about reach rather than about failure, and it
  /// moves as machines wake and sleep — which is a property of libraries that
  /// live on other computers, not a fault.
  /// Counted over what is actually listed. A hidden library's songs can be
  /// played — hiding does not change that — but they are not among the music
  /// somebody can go and find, and a figure that counted them would be
  /// answering a question nobody asked.
  int get availableTrackCount => _library.allTracks
      .where((t) => !_isHiddenLibraryTrack(t) && standingFor(t).isPlayable)
      .length;

  /// How many separate libraries are currently answering, this phone aside.
  ///
  /// Hidden ones are not counted. They are still connected and still serving —
  /// nothing about hiding disconnects anything — but this figure sits beside
  /// "available now" in a sentence about what is within reach, and a library
  /// deliberately taken out of the lists is not within reach in the sense that
  /// sentence means.
  int get connectedLibraryCount =>
      _devices.where((d) => !d.hidden && isReachable(d.id)).length;

  /// How many libraries this player can reach right now, this phone included.
  ///
  /// The number every "across N libraries" sentence counts, and it exists as
  /// one getter because three screens were each adding one to
  /// [connectedLibraryCount] in their own way and a fourth was not — so with a
  /// single computer paired, one tab said "1 library" while the next said
  /// "across 2". Whether the phone counts as a library is a product question
  /// with one answer (it does; that is the whole premise), and it should be
  /// answered here rather than at each call site.
  int get reachableLibraryCount => connectedLibraryCount + 1;

  /// Whether a copy of [track] may be taken onto this phone.
  ///
  /// Three questions in one, and they have to be asked together: the file must
  /// not already be here, the library holding it must be reachable, and it must
  /// permit downloading. The third is new and is the reason this exists — a
  /// shared library may allow streaming and refuse copies, and every download
  /// affordance in the interface has to read the same answer or the app will
  /// offer a button that fails.
  ///
  /// Asked of the device rather than of a composed [MusicLibrary], and that is
  /// not a style choice. This runs inside the build of every visible row, and
  /// the controller notifies several times a second during a sync; going
  /// through [libraryForDevice] would count the whole track table once per row
  /// per notification to answer a question that is two booleans and a
  /// timestamp. The composed object is for describing a library, not for
  /// interrogating one.
  bool canDownload(Track track) {
    if (track.isPlayableOffline) return false;
    if (track.isPluginTrack) {
      // The same three questions, asked of a plugin. It has to be running —
      // which is this kind of library's whole notion of reachable, there being
      // no machine to be asleep — and its manifest has to permit copies. A
      // plugin that streams and refuses downloads is the ordinary case for a
      // music service, and it is exactly the shape a shared library already
      // has, so every row in the app already knows how to draw it.
      final plugin = _plugins?.pluginFor(track);
      return plugin != null && plugin.isDownloadable;
    }
    final device = deviceForTrack(track);
    if (device == null) return false;
    return isReachable(device.id) && device.grant.allowsDownloadNow();
  }

  /// Whether [track] may be streamed from the library that holds it.
  ///
  /// The other half of [canDownload], and the half that was missing: a grant
  /// can permit downloading and refuse streaming, and an expired grant permits
  /// neither. Without this the phone would draw a row as playable, hand the
  /// player a URL, and have the far end refuse it — with the library described
  /// as "Access ended" on the screen next door.
  ///
  /// Cheap for the same reason [canDownload] is, and for the same call site:
  /// [standingFor] runs for every row in every list.
  bool _canStream(PairedDevice device) =>
      isReachable(device.id) && device.grant.allowsStreamingNow();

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

    if (track.isPluginTrack) {
      final plugin = _plugins?.pluginFor(track);
      if (plugin == null) {
        // The plugin is switched off or gone. Unreachable, and there is no
        // name to offer — the same answer, and the same silence, as a song
        // belonging to a computer this phone has forgotten.
        return const TrackStanding(TrackAvailability.unavailable);
      }
      return TrackStanding(
        // Permitted as well as present, exactly as a paired library's songs
        // are. A plugin whose manifest declares nothing streamable is one
        // whose songs are listed and cannot be started, which is a real state
        // — the example plugin ships that way — and drawing it as playable
        // would promise sound nothing can produce.
        plugin.isStreamable
            ? TrackAvailability.streamable
            : TrackAvailability.unavailable,
        deviceName: plugin.name,
      );
    }

    final device = deviceForTrack(track);
    if (device == null) {
      // The audio belongs to a computer that has been disconnected since, or
      // to none this phone has ever heard of. Unreachable, and there is no
      // name to offer.
      return const TrackStanding(TrackAvailability.unavailable);
    }
    return TrackStanding(
      // Reachable *and* permitted. A library that is awake and has said this
      // phone may not stream from it is exactly as unable to produce sound as
      // one that is asleep, and drawing the row as playable would promise
      // something the far end has already said it will refuse.
      _canStream(device)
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
    if (device == null || !_canStream(device)) return null;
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
  ///
  /// Called from every place the answer can move — a connection made or lost, a
  /// device paired or forgotten, a download finished, the switch flipped —
  /// rather than being recomputed inside the store, which has no way of knowing
  /// any of those things happened.
  void _applyVisibility() {
    _library.applyVisibility(
      // Two different reasons a song stays out of the lists, kept apart all the
      // way down. One is a fact — nothing can play this right now — and the
      // "show music from libraries that are away" switch is the answer to it.
      // The other is a choice somebody made about a whole library, and the way
      // back from it is to un-hide that library. Passing them as one predicate
      // would let that switch overrule the choice, which is how you end up
      // hiding a library and watching its songs reappear because of a setting
      // about something else entirely.
      isHidden: (track) => standingFor(track).isHidden,
      isExcluded: _isHiddenLibraryTrack,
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
  bool get hasChosenSyncSetup => _db.getBoolSetting(SettingKeys.syncSetupDone);

  void markSyncSetupDone() =>
      _db.setBoolSetting(SettingKeys.syncSetupDone, true);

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
        message:
            '${interrupted.remaining} '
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

    unawaited(
      _backgroundTime.hold().then((held) {
        if (held) return;
        // Nothing was lent — an older iPhone, or a platform with no such idea.
        // Then this is the old behaviour, which was always the safe one.
        _pauseForBackground();
      }),
    );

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
    _server =
        registeredDevice(_db.getSetting(SettingKeys.pairedServerId)) ??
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
      final seen = device.copyWith(
        lastSeen: DateTime.now(),
        // How big this library says it is, written down every time it answers.
        // Explore reads it to describe a library that has since gone to sleep,
        // and a source that forgot its own size the moment it went offline
        // would read as broken rather than as away.
        trackCount: status.trackCount,
      );
      await _remember(seen);
      _replaceDevice(seen);
      // Recorded for every library, not only the active one — see [_protocols].
      _protocols[device.id] = status.protocolVersion;
      if (isActive) {
        _updateNeeded = Compatibility.ok;
        _serverVersion = status.appVersion;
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
    // The library's own name, and only "that library" when it has not given
    // one. The machine on the other end is not assumed to be this person's, so
    // there is no "your computer" to send them to — but there is almost always
    // a name, because a status reply carries one.
    final named = status.appVersion.isEmpty
        ? (status.deviceName.isEmpty ? 'that library' : status.deviceName)
        : '${status.deviceName} (version ${status.appVersion})';

    return switch (verdict) {
      Compatibility.updateThisDevice =>
        'This phone is running Swayve $kAppVersion, which is too old for '
            '$named. Update the app on this phone to connect again.',
      Compatibility.updatePeer =>
        'The Swayve app on $named is too old for this phone. Update it there '
            'to connect again.',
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
  }) => _pair(host: host, port: port, code: code);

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

      await _finishConnecting(
        result: result,
        host: host,
        port: port,
        expectedId: expectedId,
        name: name,
        // A live pairing code is, by definition, someone pairing their own
        // phone with their own computer — the one path that has ever meant
        // "my own computer" rather than "somebody else's library".
        kind: LibraryKind.myComputer,
      );
      _busy = false;
      // A pairing that has been accepted is finished. It used to keep the
      // caller waiting here for the library to be read and then for every song
      // on it to transfer — minutes, on a camera screen with a spinner over it,
      // during which the only way to discover it had worked was to give up and
      // leave. Whatever happens next is the next screen's business.
      notifyListeners();
      return true;
    } on LibraryClientException catch (error, stack) {
      // The sentence is already written for a reader; the exception behind it
      // is not, and this is the last place it exists.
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
      // Anything that is not a [LibraryClientException] got here without
      // passing the client's own translation, so there is nothing written for
      // a reader to fall back on. Saying what it cost is the honest answer;
      // the exception itself goes on the record at the same moment.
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

  /// Whether a Library Card's invite would still work, and what it's an
  /// invite *to* — read once, before "Shared with you" is shown, and never
  /// again silently on its behalf.
  ///
  /// Tries the library's LAN address first and only reaches for
  /// [InvitePayload.relayUrl] — when there is one — after that address proves
  /// unreachable, for the same reason [redeemInvite] does: a library on the
  /// same Wi‑Fi has no business going through somebody else's relay.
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

  /// Redeems an invite once a person has seen its preview and chosen Connect.
  ///
  /// Tries the LAN address first — the fast, private path, and today's only
  /// one — and falls back to [InvitePayload.relayUrl] only when that address
  /// is unreachable and a relay was offered. A library that answered "no" for
  /// any other reason — revoked, expired, exhausted — will say the same thing
  /// over the relay, so there is nothing to gain by trying twice.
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
      deviceId: _identity.id,
      deviceName: _identity.name,
    );
  }

  /// The shared tail of every way a phone ends up with a new library: writes
  /// the device, makes it the active one, and updates what the rest of the
  /// app shows. What used to be the last third of `_pair` alone, before an
  /// invite gave connecting a second front door.
  Future<void> _finishConnecting({
    required ({String token, ServerStatus server, LibraryGrant grant}) result,
    required String host,
    required int port,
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
      // Whose library this is. A live pairing code always means the phone's
      // own computer; an invite always means somebody else's — see the two
      // call sites, [_pair] and [redeemInvite], which is the only place
      // either one decides this.
      kind: kind,
      // What this computer says the token may do, and how big it says it is.
      // Both are read here because it is the one moment the far end is
      // certain to be talking to us — and because Explore has to be able to
      // describe a library that goes to sleep immediately afterwards.
      grant: result.grant,
      trackCount: result.server.trackCount,
    );

    // Added to the registry rather than replacing it. A phone used to be
    // allowed one computer and every other pairing was deleted here, which
    // meant connecting the laptop cost you the desktop — and, worse, cost you
    // the desktop's half of the library the next time a sync ran and read it
    // as deleted. Connecting again to a library already in the list is an
    // update: the token is reissued and the old one stops working, which is
    // exactly what reconnecting is supposed to mean.
    await _remember(device);
    _devices = [
      device,
      for (final existing in _devices)
        if (existing.id != device.id) existing,
    ];
    _links[device.id] = LinkState.connected;

    // The library just connected becomes the one the sync controls act on.
    // Somebody who just finished connecting to a machine is asking about that
    // machine.
    _db.setSetting(SettingKeys.pairedServerId, device.id);
    _server = device;
    _link = LinkState.connected;
    // Its library can be streamed from now, which changes what is hidden.
    _applyVisibility();
  }

  /// Finds computers on this network, broadcasting first and sweeping the
  /// subnet only if that turns up nothing.
  Future<List<DiscoveredServer>> discoverComputers() async {
    final broadcast = await _discovery.find(
      timeout: const Duration(seconds: 2),
    );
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
    _protocols.remove(deviceId);

    if (_server?.id == deviceId) {
      _server = _devices.firstOrNull;
      _plan = null;
      _updateNeeded = Compatibility.ok;
      _serverVersion = '';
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
      ..record(
        PendingLike(
          trackId: track.id,
          hash: track.hash,
          liked: liked,
          at: track.likedAt ?? DateTime.now(),
        ),
      )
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
  /// The library that should be told about a like, when there is one.
  ///
  /// Whichever one holds the song. This used to be the active computer for
  /// every like regardless, which was wrong the moment a phone could be paired
  /// with two: hearting something on the laptop while the desktop was the
  /// active one posted the like to the desktop, which answered 404 because it
  /// has never heard of that track — and the like was then dropped as
  /// undeliverable rather than kept for the machine that wanted it.
  ///
  /// Null when the song has no known library, when that library is asleep, or
  /// when it is too old to keep likes. All three mean the same thing here: not
  /// now, leave it in the outbox.
  PairedDevice? _likeDestination(PendingLike like) {
    final track = _library.trackById(like.trackId);
    final device = track == null ? null : deviceForTrack(track);
    if (device == null || !isReachable(device.id)) return null;

    // Asked rather than attempted. A computer from before protocol
    // [kLikesProtocol] answers 404 to every one of these, and posting a
    // library's worth of likes at a wall to find that out would be slower and
    // no more informative than reading the version it already told us.
    if ((_protocols[device.id] ?? 1) < kLikesProtocol) return null;
    return device;
  }

  Future<void> _flushLikes() async {
    if (_flushingLikes) return;
    if (_devices.isEmpty) return;
    if (LikeOutbox.load(_db).isEmpty) return;

    _flushingLikes = true;
    // One client per library, opened on demand and closed together at the end,
    // so a queue holding likes for three computers does not open and tear down
    // a connection per entry.
    final clients = <String, LibraryClient>{};
    try {
      while (true) {
        final owed = LikeOutbox.load(_db).entries;
        if (owed.isEmpty) return;

        // Whether this pass managed to deliver anything at all. Without it a
        // queue whose every entry belongs to a sleeping computer would spin
        // this loop forever: nothing is delivered, nothing is forgotten, and
        // the outbox is never empty.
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
            // Asleep, unreachable, or a pairing that was revoked. The queue is
            // the entire point: what is left stays where it is and goes out
            // the next time this phone finds that library. Only this library's
            // entries are abandoned — the others may still be deliverable.
            clients[device.id] = _nullClient;
            continue;
          }

          delivered = true;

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

        if (!delivered) return;
      }
    } finally {
      _flushingLikes = false;
      for (final client in clients.values) {
        if (!identical(client, _nullClient)) client.close();
      }
    }
  }

  /// Stands in for "this library is not worth trying again on this pass".
  ///
  /// A sentinel rather than a nullable map value, so that "not looked up yet"
  /// and "looked up and unusable" stay different answers — the first should be
  /// resolved, the second should be skipped.
  static final LibraryClient _nullClient = LibraryClient(
    baseUri: Uri(scheme: 'http', host: '127.0.0.1', port: 1),
    token: '',
  );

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
    final reachable = _devices
        .where((device) => isReachable(device.id))
        .toList();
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
        _library.syncableTracks.where(
          (t) => t.syncState != SyncState.downloaded,
        ),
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
        otherQuality: SyncEngine.tracksAtOtherQuality(
          _library.allTracks,
          downloadProfile,
        ),
      );
      _lastCheckedAt = DateTime.now();
      _sync = SyncStatus(phase: SyncPhase.idle, total: missing.length);
      _applyVisibility();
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
      // This sentence lands in two places at once — the sync status line and
      // the "last problem" row — so it has to read as a standalone fact about
      // the library rather than as the tail of a sentence about an exception.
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
    // the other. The plugin side reports itself through the rows it moves;
    // the computer side owns the progress bar on the Sync screen, which is why
    // that half keeps `_engine.beginRun`.
    final plugins = fromPlugins.isEmpty || _pluginDownloader == null
        ? null
        : _downloadFromPlugins(fromPlugins);

    if (fromComputers.isNotEmpty && _devices.isNotEmpty) {
      _engine.beginRun();
      _stopping = false;
      await _downloadAcross(fromComputers);
    }
    await plugins;
  }

  /// Fetches the plugin half of a selection.
  ///
  /// Deliberately outside the sync run and its progress reporting. A sync is a
  /// conversation with one computer that this app can measure precisely — it
  /// knows the file sizes before it starts — and a plugin download is a fetch
  /// from a service that has promised nothing about how big anything is.
  /// Folding the second into the first would put a percentage on screen that
  /// was quietly a guess.
  Future<void> _downloadFromPlugins(List<Track> tracks) async {
    final downloader = _pluginDownloader;
    if (downloader == null) return;
    await downloader.download(tracks);
    final failure = downloader.lastError;
    if (failure != null) _error = failure;
    _applyVisibility();
    notifyListeners();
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
          ? 'None of these songs can be downloaded right now — the '
                'libraries holding them are not connected.'
          : "Can't reach the library holding this music right now.";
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
        message:
            'This would go over your ${formatBytes(budget)} storage '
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
  ///
  /// The row survives — this is the difference between deleting a download and
  /// forgetting a song. What was a file on this phone becomes a song in a
  /// library again, which is to say it plays if that library is awake and says
  /// so plainly if it is not. Getting it back is a download, and the sync
  /// screen's own plan is refreshed here so it knows that immediately.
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
  ///
  /// The question is **can this come back onto the phone**, not can it still be
  /// heard, and the difference is the whole reason this is written out rather
  /// than reusing [_canStream]. Three situations answer no, and only one of
  /// them is "the machine is asleep":
  ///
  /// * the library is unreachable, or has been forgotten entirely;
  /// * its grant has lapsed, so it is awake and answering and will still refuse;
  /// * it lends but does not give — streaming allowed, downloading not — so the
  ///   copy on this phone is the only one there will ever be.
  ///
  /// Asking about streaming instead would get two of those backwards: it would
  /// call a lapsed-grant library "not connected" when it is sitting on the same
  /// Wi‑Fi, and it would call a lend-only library's downloads recoverable when
  /// nothing can ever fetch them again.
  bool isStranded(Track track) {
    if (track.syncState != SyncState.downloaded) return false;
    final device = deviceForTrack(track);
    if (device == null) return true;
    return !isReachable(device.id) || !device.grant.allowsDownloadNow();
  }

  /// How many of [tracks] could not be fetched back after being deleted.
  ///
  /// The number a confirmation has to say out loud. Deleting a download is
  /// ordinarily reversible in a second — the library is right there and the
  /// song comes back — but for these, the copy on this phone is the only one
  /// within reach and pressing delete is the moment that stops being true.
  /// Saying so before the fact is the whole difference between an informed
  /// choice and a surprise.
  int strandedBy(List<Track> tracks) => tracks.where(isStranded).length;

  /// The bytes [tracks] are holding on this phone.
  int heldBytes(List<Track> tracks) => tracks
      .where((t) => t.syncState == SyncState.downloaded)
      .fold(0, (total, t) => total + t.heldSize);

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

  /// What the plugins looked like the last time this passed the news on.
  String? _pluginsWere;

  /// Passes a plugin change on, but only when it is one this object's readers
  /// can see.
  ///
  /// ## Why this is filtered rather than forwarded
  ///
  /// Because forwarding it was measurably expensive. `PluginCatalog` notifies
  /// far more often than its libraries change: once when a search starts and
  /// again when it ends, once per page of a browse, and — the loud one — once
  /// per batch of six covers as artwork fills in behind a list somebody is
  /// already scrolling. Every one of those reached every `context.watch` on
  /// this controller, and the busiest of those is the track list, which rebuilds
  /// each visible row and re-derives each row's standing when it does.
  ///
  /// So a plugin fetching artwork for a page of results was rebuilding every
  /// song row on screen, several times a second, to redraw rows whose every
  /// visible fact was unchanged. That is the stutter, and it got worse exactly
  /// when a library was at its most interesting.
  ///
  /// The signature is the answer to the only question this object asks the
  /// catalogue — which plugins are running and how much each is holding — so
  /// comparing it forwards precisely the changes that alter what [libraries]
  /// would return, and drops the rest. A screen that genuinely wants the finer
  /// grain listens to `PluginCatalog` directly, as the library page does.
  void _onPluginsChanged() {
    final now = _plugins?.librariesSignature;
    if (now == _pluginsWere) return;
    _pluginsWere = now;
    notifyListeners();
  }

  @override
  void dispose() {
    // Detached before this stops being able to notify. A listener left on the
    // catalogue would call `notifyListeners` on a disposed notifier the next
    // time a plugin did anything, which throws.
    _plugins?.removeListener(_onPluginsChanged);
    super.dispose();
  }
}
