import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import '../models/track.dart';
import 'library_store.dart';

/// Resolves a streaming URL for a track that isn't downloaded yet.
///
/// Returns null when the computer isn't reachable, which is the normal case
/// away from home — the player then refuses to start rather than hanging.
typedef RemoteAudioResolver = Uri? Function(Track track);

/// Playback, queue and transport state.
///
/// The rule that makes the product work offline lives here: if a track has a
/// verified local file, that file is played. The computer is only ever a
/// fallback, never a requirement.
class PlayerController extends ChangeNotifier {
  PlayerController({required LibraryStore library, AudioPlayer? player})
      : _library = library,
        _player = player ?? AudioPlayer() {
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
  }

  final AudioPlayer _player;
  final LibraryStore _library;

  StreamSubscription<int?>? _indexSubscription;
  StreamSubscription<PlayerState>? _stateSubscription;
  StreamSubscription<Object>? _errorSubscription;

  List<Track> _queue = const [];
  int _index = 0;
  String? _queueTitle;
  String? _lastError;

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

  bool get hasNext => _index < _queue.length - 1;
  bool get hasPrevious => _index > 0;

  Stream<Duration> get positionStream => _player.positionStream;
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

  /// Replaces the queue and starts playing at [startIndex].
  Future<void> playAll(
    List<Track> tracks, {
    int startIndex = 0,
    String? queueTitle,
  }) async {
    final playable = tracks.where(_canPlay).toList();
    if (playable.isEmpty) {
      _lastError = tracks.isEmpty
          ? null
          : 'Nothing here is downloaded yet. Sync it first to play offline.';
      notifyListeners();
      return;
    }

    // Keep the requested song selected even when unplayable tracks were
    // filtered out of the queue.
    final anchor = (startIndex >= 0 && startIndex < tracks.length)
        ? tracks[startIndex]
        : null;
    var resolvedIndex = anchor == null ? 0 : playable.indexWhere((t) => t.id == anchor.id);
    if (resolvedIndex < 0) resolvedIndex = 0;

    final generation = ++_loadGeneration;
    _loading = true;
    _queue = playable;
    _index = resolvedIndex;
    _queueTitle = queueTitle;
    _lastError = null;
    notifyListeners();

    try {
      final loading = _player.setAudioSources(
        [for (final track in playable) _sourceFor(track)],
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

  Future<void> next() async {
    if (!hasNext) return;
    await _player.seekToNext();
  }

  /// Restarts the current song if it's already a few seconds in — the standard
  /// music-player behaviour — otherwise steps back a track.
  Future<void> previous() async {
    if (_player.position > const Duration(seconds: 3) || !hasPrevious) {
      await _player.seek(Duration.zero);
      return;
    }
    await _player.seekToPrevious();
  }

  Future<void> seek(Duration position) => _player.seek(position);

  Future<void> stop() async {
    await _player.stop();
    _queue = const [];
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
    } finally {
      if (generation == _loadGeneration) _loading = false;
    }
  }

  void clearError() {
    _lastError = null;
    notifyListeners();
  }

  // --------------------------------------------------------------- internals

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
    unawaited(_indexSubscription?.cancel());
    unawaited(_stateSubscription?.cancel());
    unawaited(_errorSubscription?.cancel());
    unawaited(_player.dispose());
    super.dispose();
  }
}
