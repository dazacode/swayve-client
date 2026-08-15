import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import '../database/app_database.dart';
import '../models/track.dart';
import 'library_store.dart';
import 'queue_order.dart';

/// Resolves a streaming URL for a track that isn't downloaded yet.
///
/// Returns null when the computer isn't reachable, which is the normal case
/// away from home — the player then refuses to start rather than hanging.
typedef RemoteAudioResolver = Uri? Function(Track track);

/// What happens when the queue runs out.
enum PlayerRepeat {
  /// Playback stops at the end of the queue.
  off,

  /// The queue starts again from the top.
  all,

  /// The current song repeats until told otherwise.
  one;

  PlayerRepeat get next => switch (this) {
        PlayerRepeat.off => PlayerRepeat.all,
        PlayerRepeat.all => PlayerRepeat.one,
        PlayerRepeat.one => PlayerRepeat.off,
      };
}

/// Playback, queue and transport state.
///
/// The rule that makes the product work offline lives here: if a track has a
/// verified local file, that file is played. The computer is only ever a
/// fallback, never a requirement.
class PlayerController extends ChangeNotifier {
  PlayerController({
    required LibraryStore library,
    AudioPlayer? player,
    AppDatabase? database,
  })  : _library = library,
        _db = database,
        _player = player ?? AudioPlayer() {
    _restorePreferences();

    _indexSubscription = _player.currentIndexStream.listen((index) {
      // While a new queue is loading the platform still reports the outgoing
      // one, so ignore it until the load settles — otherwise tapping a song
      // starts a different song.
      if (_loading) return;
      if (index == null || index < 0 || index >= _queue.length) return;
      if (_index == index) return;
      _index = index;
      _registerPlay();
      notifyListeners();
    });

    _stateSubscription = _player.playerStateStream.listen((_) {
      notifyListeners();
    });

    _errorSubscription = _player.errorStream.listen((error) {
      _lastError = _describePlaybackError(error);
      notifyListeners();
    });

    // Subscribed here rather than folded into the `map` on [positionStream],
    // because that stream has several listeners at once — the desktop strip,
    // the mini player and Now Playing can all be alive together — and a `map`
    // with a side effect in it would run the settle once per listener. One
    // subscription owned by the controller keeps the decision in one place.
    _positionSubscription = _player.positionStream.listen(_settleSeek);
  }

  /// just_audio's front end, which is not the same thing as just_audio's
  /// player: on Windows and Android the engine underneath this object is
  /// `sound_engine`, so that the signal chain has somewhere to run. Nothing in
  /// this file can tell the difference, which is the point — the substitution
  /// is made once, in `main()`, and the reasoning lives there.
  final AudioPlayer _player;

  final LibraryStore _library;

  /// Optional, so tests can build a controller without a database.
  final AppDatabase? _db;

  StreamSubscription<int?>? _indexSubscription;
  StreamSubscription<PlayerState>? _stateSubscription;
  StreamSubscription<Object>? _errorSubscription;
  StreamSubscription<Duration>? _positionSubscription;

  /// The running order — exactly what the player will play, in order.
  List<Track> _queue = const [];

  /// The same songs in the order they were handed over (album order, search
  /// results, …). Kept so turning shuffle off restores the real sequence.
  List<Track> _natural = const [];

  int _index = 0;
  String? _queueTitle;
  String? _lastError;

  bool _shuffle = false;
  PlayerRepeat _repeat = PlayerRepeat.off;

  final _random = math.Random();

  Timer? _sleepTimer;
  DateTime? _sleepAt;

  /// True between asking the platform to load a queue and that load settling.
  bool _loading = false;

  /// Incremented per load so a superseded load can't publish its result.
  int _loadGeneration = 0;

  /// Set by the app wiring so the player can stream from a connected computer.
  RemoteAudioResolver? remoteResolver;

  // ------------------------------------------------------------------ state

  AudioPlayer get raw => _player;
  List<Track> get queue => _queue;
  int get index => _index;
  String? get queueTitle => _queueTitle;
  String? get lastError => _lastError;

  Track? get current =>
      (_index >= 0 && _index < _queue.length) ? _queue[_index] : null;

  bool get hasTrack => current != null;
  bool get isPlaying => _player.playing;

  bool get isBuffering =>
      _player.processingState == ProcessingState.loading ||
      _player.processingState == ProcessingState.buffering;

  bool get shuffle => _shuffle;
  PlayerRepeat get repeat => _repeat;

  /// When playback will stop by itself, or null when no timer is set.
  DateTime? get sleepAt => _sleepAt;

  Duration? get sleepRemaining {
    final at = _sleepAt;
    if (at == null) return null;
    final left = at.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// Whether the skip buttons should be live.
  ///
  /// Repeating the whole queue always leaves somewhere to go; otherwise it is
  /// plain position in the running order, because shuffling reorders [queue]
  /// itself rather than asking the platform to play it out of sequence.
  bool get hasNext {
    if (_queue.length < 2) return false;
    if (_repeat == PlayerRepeat.all) return true;
    return _index < _queue.length - 1;
  }

  bool get hasPrevious {
    if (_queue.length < 2) return false;
    if (_repeat == PlayerRepeat.all) return true;
    return _index > 0;
  }

  /// Positions in [queue] still to come, in the order they will really play.
  List<int> get upcomingIndices {
    if (_queue.isEmpty || _index + 1 >= _queue.length) return const [];
    return [for (var i = _index + 1; i < _queue.length; i++) i];
  }

  /// Where a seek asked to go, until the engine has actually got there.
  ///
  /// This is what stops the scrubber flickering. `seek` returns as soon as the
  /// request is made, but the position stream goes on reporting the *old*
  /// position for as long as the backend takes to move — a few frames on a
  /// local file, longer over the network. Every scrubber in the product
  /// released its drag value the instant it called `seek`, so the bar snapped
  /// back to where the song used to be, sat there for a tick or two, then
  /// jumped forward: drag to the middle of a six-minute song and it visibly
  /// bounces between the middle and thirteen seconds.
  ///
  /// Holding the target here rather than in each scrubber means the three of
  /// them — the full-screen player, the desktop strip and Now Playing's own
  /// line — cannot disagree about it, and a fourth one added later gets it
  /// without knowing the problem exists.
  Duration? _seekTarget;

  /// When the current seek was asked for, so a target can never stick forever
  /// if the engine simply never reports near it.
  DateTime? _seekAt;

  /// How close the engine has to land before the target is released.
  ///
  /// The stream ticks roughly five times a second during playback, so anything
  /// under about a quarter of a second is the same instant as far as a seek is
  /// concerned. Too tight and the target is held until the timeout on a backend
  /// that lands a hair off; too loose and the bar releases while the engine is
  /// still audibly somewhere else.
  static const _seekSettled = Duration(milliseconds: 500);

  /// The longest a target is held with no sign of the engine arriving.
  ///
  /// A seek that never lands — a source that failed, a track changed underneath
  /// it — must not leave the scrubber frozen at a position nothing is playing.
  static const _seekGivesUp = Duration(seconds: 3);

  /// What the interface should draw: the seek's destination while one is in
  /// flight, and the engine's own answer the rest of the time.
  Duration _displayed(Duration raw) => _seekTarget ?? raw;

  /// Releases the target once the engine agrees, or once it has had long
  /// enough not to.
  void _settleSeek(Duration raw) {
    final target = _seekTarget;
    if (target == null) return;
    final arrived = (raw - target).abs() <= _seekSettled;
    final waited = _seekAt != null &&
        DateTime.now().difference(_seekAt!) > _seekGivesUp;
    if (!arrived && !waited) return;
    _seekTarget = null;
    _seekAt = null;
  }

  /// Forgets any seek in flight. Called wherever the position becomes
  /// meaningless — a new queue, a jump to another song, stopping altogether —
  /// because a target left over from the last track would pin the new one's
  /// scrubber to a time it has no reason to be at.
  void _clearSeek() {
    _seekTarget = null;
    _seekAt = null;
  }

  /// Playback position, sampled for display.
  ///
  /// The backend scales its emission rate to the length of the track, so a
  /// short one is reported roughly every frame. Nothing on screen can use that:
  /// a seek bar moves less than a pixel between frames. What it does do is
  /// rebuild a slider — and republish its accessibility node — sixty times a
  /// second, which on Windows leaves the platform's accessibility bridge
  /// rejecting the same malformed update every frame for as long as music is
  /// playing.
  ///
  /// A tenth of a second is finer than the eye resolves on a progress bar and
  /// an order of magnitude less work.
  Stream<Duration> get positionStream => _player.positionStream
      .map(_displayed)
      .distinct(
        (previous, next) =>
            (next - previous).abs() < const Duration(milliseconds: 100),
      );

  /// The unsampled stream, for anything that needs every update.
  Stream<Duration> get rawPositionStream =>
      _player.positionStream.map(_displayed);
  Stream<Duration> get bufferedPositionStream => _player.bufferedPositionStream;
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;

  /// The track's real duration once known, falling back to the tagged value so
  /// the seek bar isn't empty while loading.
  Duration get duration {
    final reported = _player.duration;
    if (reported != null && reported > Duration.zero) return reported;
    return current?.duration ?? Duration.zero;
  }

  // -------------------------------------------------------------- transport

  /// Replaces the queue and starts playing.
  ///
  /// [startIndex] names the song to begin on. Omitting it means "no particular
  /// song", which is the difference between the two buttons on an album: Play
  /// starts at the top, Shuffle starts anywhere.
  ///
  /// Passing [shuffle] turns shuffle mode on or off as part of starting
  /// playback, so a Shuffle button leaves the toggle in the player reading
  /// "on" rather than quietly handing over a pre-scrambled list.
  Future<void> playAll(
    List<Track> tracks, {
    int? startIndex,
    String? queueTitle,
    bool? shuffle,
  }) async {
    final playable = tracks.where(_canPlay).toList();
    if (playable.isEmpty) {
      // Two different situations, and the advice for them is opposite. Nothing
      // downloaded *and nothing reachable* means the machines holding this
      // music are not around, and telling somebody to sync would be telling
      // them to do the one thing that also cannot happen right now.
      _lastError = tracks.isEmpty
          ? null
          // "Libraries", and "download" rather than "sync": sync is the
          // background operation that keeps a whole library in step, and what
          // is being suggested here is keeping these particular songs.
          : 'None of this is on this device, and the libraries holding it are '
              'not connected. Reconnect to one of them, or download these '
              'songs while you are in range.';
      notifyListeners();
      return;
    }

    if (shuffle != null) {
      _shuffle = shuffle;
      _persist(SettingKeys.shuffle, '$shuffle');
    }

    // Keep the requested song selected even when unplayable tracks were
    // filtered out of the queue.
    final anchor = (startIndex != null &&
            startIndex >= 0 &&
            startIndex < tracks.length)
        ? tracks[startIndex]
        : null;

    final running = _shuffle ? _rolled(playable, anchor) : playable;
    var resolvedIndex =
        anchor == null ? 0 : running.indexWhere((t) => t.id == anchor.id);
    if (resolvedIndex < 0) resolvedIndex = 0;

    final generation = ++_loadGeneration;
    _loading = true;
    _natural = playable;
    _queue = running;
    _index = resolvedIndex;
    _queueTitle = queueTitle;
    _lastError = null;
    notifyListeners();

    try {
      final loading = _player.setAudioSources(
        [for (final track in running) _sourceFor(track)],
        initialIndex: resolvedIndex,
        initialPosition: Duration.zero,
      );

      // `play()` doesn't complete until playback *finishes*, so it must never
      // be awaited. Requesting it now — rather than after the load — means
      // sound starts the moment the source is ready.
      _requestPlay();

      await loading;

      // A newer request arrived while this one was loading; let it win.
      if (generation != _loadGeneration) return;

      await _applyModes();
      if (generation != _loadGeneration) return;

      _index = _player.currentIndex ?? resolvedIndex;
      _loading = false;
      _registerPlay();
    } on PlayerException catch (error) {
      if (generation == _loadGeneration) {
        _loading = false;
        _lastError = _describePlaybackError(error);
      }
    } catch (error) {
      if (generation == _loadGeneration) {
        _loading = false;
        _lastError = _describePlaybackError(error);
      }
    }
    if (generation == _loadGeneration) notifyListeners();
  }

  Future<void> playTrack(Track track, {String? queueTitle}) =>
      playAll([track], queueTitle: queueTitle);

  Future<void> togglePlayPause() async {
    if (!hasTrack) return;
    if (_player.playing) {
      await _player.pause();
    } else {
      _requestPlay();
    }
    notifyListeners();
  }

  /// Starts playback without waiting for it to finish.
  ///
  /// `AudioPlayer.play()` returns a future that completes only when the audio
  /// ends or is paused, so anything that awaits it stalls until then.
  void _requestPlay() {
    unawaited(
      _player.play().catchError((Object error) {
        _lastError = _describePlaybackError(error);
        notifyListeners();
      }),
    );
  }

  /// Stops playback where it stands, keeping the queue and position.
  ///
  /// Separate from [togglePlayPause] because the reason for pausing sometimes
  /// comes from outside the transport controls — headphones being unplugged,
  /// for instance — and those callers must not accidentally start playback.
  Future<void> pause() async {
    if (!_player.playing) return;
    await _player.pause();
    notifyListeners();
  }

  Future<void> next() async {
    if (!hasNext) return;
    _clearSeek();
    await _player.seekToNext();
  }

  // ------------------------------------------------------- shuffle & repeat

  /// Flips shuffle, re-rolling the running order when turning it on and
  /// restoring the original sequence when turning it off.
  ///
  /// The song playing right now keeps playing either way, from where it had
  /// got to — only what comes after it changes.
  Future<void> toggleShuffle() => setShuffle(!_shuffle);

  Future<void> setShuffle(bool enabled) async {
    if (_shuffle == enabled) return;
    _shuffle = enabled;
    _persist(SettingKeys.shuffle, '$enabled');

    final playing = current;
    if (playing == null) {
      notifyListeners();
      return;
    }

    final running = enabled ? _rolled(_natural, playing) : _natural;
    var index = running.indexWhere((track) => track.id == playing.id);
    if (index < 0) index = 0;

    await _replaceQueue(running, index);
    notifyListeners();
  }

  List<Track> _rolled(List<Track> tracks, Track? anchor) =>
      rollShuffled(tracks, anchor: anchor, random: _random);

  /// Steps off → repeat all → repeat one → off, the order every music player
  /// uses, so one control covers three states.
  Future<void> cycleRepeat() => setRepeat(_repeat.next);

  Future<void> setRepeat(PlayerRepeat mode) async {
    if (_repeat == mode) return;
    _repeat = mode;
    _persist(SettingKeys.repeatMode, mode.name);
    notifyListeners();
    await _applyModes();
    notifyListeners();
  }

  /// Pushes the repeat setting down to the platform.
  ///
  /// The platform's own shuffle stays off on purpose. Owning the running order
  /// here is what lets the queue be reordered while shuffled, keeps "Up next"
  /// honest without interrogating the backend, and means a backend with no
  /// shuffle support behaves identically to one that has it.
  Future<void> _applyModes() async {
    try {
      await _player.setShuffleModeEnabled(false);
      await _player.setLoopMode(switch (_repeat) {
        PlayerRepeat.off => LoopMode.off,
        PlayerRepeat.all => LoopMode.all,
        PlayerRepeat.one => LoopMode.one,
      });
    } catch (_) {
      // A backend that doesn't implement looping must not break playback; the
      // repeat button simply won't take effect there.
    }
  }

  // ------------------------------------------------------------ sleep timer

  /// Stops playback after [duration]. Passing null cancels a pending timer.
  void setSleepTimer(Duration? duration) {
    _sleepTimer?.cancel();
    if (duration == null || duration <= Duration.zero) {
      _sleepTimer = null;
      _sleepAt = null;
      notifyListeners();
      return;
    }

    _sleepAt = DateTime.now().add(duration);
    _sleepTimer = Timer(duration, () {
      _sleepTimer = null;
      _sleepAt = null;
      unawaited(_player.pause());
      notifyListeners();
    });
    notifyListeners();
  }

  /// Stops when the current song ends — the option people actually want when
  /// they're falling asleep mid-album.
  void sleepAtEndOfTrack() {
    final remaining = duration - _player.position;
    setSleepTimer(remaining > Duration.zero ? remaining : null);
  }

  // ---------------------------------------------------------- queue editing

  /// Drops a song from the queue without interrupting what's playing.
  Future<void> removeFromQueue(int index) async {
    if (index < 0 || index >= _queue.length) return;
    if (index == _index) return; // Removing the current song is a skip, not an edit.

    final dropped = _queue[index];
    final updated = [..._queue]..removeAt(index);
    if (updated.isEmpty) return stop();

    _natural = [..._natural]..removeWhere((track) => track.id == dropped.id);
    await _replaceQueue(updated, index < _index ? _index - 1 : _index);
    notifyListeners();
  }

  /// Reorders the queue, keeping the playing song selected wherever it lands.
  ///
  /// Works with shuffle on as well as off: the running order is this object's
  /// to arrange, so a drag means the same thing either way. While shuffled it
  /// rearranges this roll of the dice only — turning shuffle off still brings
  /// back the album's real sequence.
  ///
  /// [to] is the destination index *after* the song has been lifted out, which
  /// is what `ReorderableListView.onReorderItem` reports.
  Future<void> reorderQueue(int from, int to) async {
    if (from < 0 || from >= _queue.length) return;
    if (from == to) return;

    final updated = moveItem(_queue, from, to);
    if (!_shuffle) _natural = updated;

    final playing = _queue[_index];
    final index = updated.indexWhere((track) => track.id == playing.id);
    await _replaceQueue(updated, index < 0 ? _index : index);
    notifyListeners();
  }

  /// Restarts the current song if it's already a few seconds in — the standard
  /// music-player behaviour — otherwise steps back a track.
  Future<void> previous() async {
    if (_player.position > const Duration(seconds: 3) || !hasPrevious) {
      // Restarting the song is a seek like any other, and the bar has to hold
      // at zero rather than sliding back from wherever it was.
      await seek(Duration.zero);
      return;
    }
    _clearSeek();
    await _player.seekToPrevious();
  }

  /// Moves playback, and holds the scrubber at the destination until the engine
  /// actually gets there.
  ///
  /// The hold is the whole point — see [_seekTarget]. Without it the bar shows
  /// where the song used to be for as long as the backend takes to move, which
  /// on a drag reads as a flicker between the old position and the new one.
  Future<void> seek(Duration position) async {
    _seekTarget = position;
    _seekAt = DateTime.now();
    // So anything reading the position off a rebuild rather than off the stream
    // is holding the same answer as the scrubber beside it.
    notifyListeners();
    await _player.seek(position);
  }

  /// Jumps straight to a position in the queue, e.g. from the queue sheet.
  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= _queue.length || index == _index) return;
    _clearSeek();
    await _player.seek(Duration.zero, index: index);
    _index = index;
    _registerPlay();
    notifyListeners();
  }

  Future<void> stop() async {
    _clearSeek();
    await _player.stop();
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepAt = null;
    _queue = const [];
    _natural = const [];
    _index = 0;
    _queueTitle = null;
    notifyListeners();
  }

  /// Queues a track to play directly after the current one.
  void playNext(Track track) {
    if (!_canPlay(track)) return;
    if (_queue.isEmpty) {
      unawaited(playTrack(track));
      return;
    }
    final updated = [..._queue]..insert(_index + 1, track);

    // Also give it a home in the unshuffled order, so turning shuffle off
    // doesn't silently drop a song the user explicitly queued.
    if (!_natural.any((t) => t.id == track.id)) {
      final natural = [..._natural];
      final at = natural.indexWhere((t) => t.id == _queue[_index].id);
      natural.insert(at < 0 ? natural.length : at + 1, track);
      _natural = natural;
    }

    unawaited(_replaceQueue(updated, _index));
  }

  Future<void> _replaceQueue(List<Track> tracks, int index) async {
    final position = _player.position;
    final generation = ++_loadGeneration;
    _loading = true;
    _queue = tracks;
    _index = index;
    notifyListeners();
    try {
      await _player.setAudioSources(
        [for (final track in tracks) _sourceFor(track)],
        initialIndex: index,
        initialPosition: position,
      );
      // Rebuilding the sources resets the platform's loop mode.
      if (generation == _loadGeneration) await _applyModes();
    } finally {
      if (generation == _loadGeneration) _loading = false;
    }
  }

  void clearError() {
    _lastError = null;
    notifyListeners();
  }

  // --------------------------------------------------------------- internals

  void _restorePreferences() {
    final db = _db;
    if (db == null) return;
    _shuffle = db.getBoolSetting(SettingKeys.shuffle);
    final stored = db.getSetting(SettingKeys.repeatMode);
    _repeat = PlayerRepeat.values.firstWhere(
      (mode) => mode.name == stored,
      orElse: () => PlayerRepeat.off,
    );
  }

  void _persist(String key, String value) => _db?.setSetting(key, value);

  bool _canPlay(Track track) {
    if (track.isPlayableOffline) return true;
    return remoteResolver?.call(track) != null;
  }

  /// Local file first, always. Streaming exists only so a song can be heard
  /// before it finishes syncing.
  AudioSource _sourceFor(Track track) {
    final tag = MediaItem(
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      duration: track.duration > Duration.zero ? track.duration : null,
      artUri: track.artworkPath == null ? null : Uri.file(track.artworkPath!),
    );

    final local = track.playablePath;
    if (track.isPlayableOffline && local != null) {
      return AudioSource.file(local, tag: tag);
    }

    final remote = remoteResolver?.call(track);
    if (remote != null) return AudioSource.uri(remote, tag: tag);

    // Should be unreachable — playAll filters these out — but a missing file
    // must not crash the player.
    return AudioSource.file(local ?? '', tag: tag);
  }

  void _registerPlay() {
    final track = current;
    if (track != null) _library.registerPlay(track.id);
  }

  String _describePlaybackError(Object error) {
    if (error is PlayerException) {
      final message = error.message ?? '';
      if (message.toLowerCase().contains('format') ||
          message.toLowerCase().contains('source')) {
        return 'This file could not be played. It may be corrupt or in an '
            'unsupported format.';
      }
      return 'Playback failed: $message';
    }
    return 'Playback failed.';
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    unawaited(_indexSubscription?.cancel());
    unawaited(_stateSubscription?.cancel());
    unawaited(_errorSubscription?.cancel());
    unawaited(_positionSubscription?.cancel());
    unawaited(_player.dispose());
    super.dispose();
  }
}
