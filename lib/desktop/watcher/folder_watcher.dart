import 'dart:async';
import 'dart:io';

import 'package:watcher/watcher.dart';

import '../../core/models/track.dart';

/// Watches the music folder and reports when it has settled after a change.
///
/// Copying an album drops a burst of filesystem events, and a large file is
/// visible long before it finishes writing. Rather than reacting per event, the
/// watcher waits for a quiet period and then asks for one rescan — which is
/// cheap because unchanged files are skipped by size + mtime.
class FolderWatcher {
  FolderWatcher({
    required this.onChanged,
    this.quietPeriod = const Duration(seconds: 3),
    this.onError,
  });

  /// Called once the folder has been quiet for [quietPeriod] after a change.
  final Future<void> Function() onChanged;

  /// Reports watcher failures (folder deleted, permissions) to the UI.
  final void Function(Object error)? onError;

  final Duration quietPeriod;

  StreamSubscription<WatchEvent>? _subscription;
  Timer? _debounce;
  String? _path;
  bool _rescanQueued = false;
  bool _rescanRunning = false;
  int _suspensions = 0;

  bool get isWatching => _subscription != null;
  String? get watchedPath => _path;

  /// Whether changes are being ignored on purpose.
  bool get isSuspended => _suspensions > 0;

  /// Stops reacting to changes until [resume] is called the same number of
  /// times.
  ///
  /// Intake is why this exists. It writes thousands of files directly into the
  /// folder being watched, and the watcher's whole design — wait for three
  /// quiet seconds, then rescan — turns that into the worst case it has: a
  /// long burst with gaps in it. Every gap longer than the quiet period starts
  /// a scan that reads files still arriving, competes with the transfer for
  /// the same disk, and is obsolete before it finishes.
  ///
  /// The caller takes on an obligation by suspending: nothing is queued while
  /// suspended, so the changes made during it are genuinely unobserved and one
  /// rescan afterwards is not optional. Intake honours that by rescanning with
  /// the hashes it has already computed, which is cheaper than the scans this
  /// avoids.
  ///
  /// Counted rather than boolean so two overlapping suspensions cannot have
  /// the first one to finish speak for both.
  void suspend() {
    _suspensions++;
    _debounce?.cancel();
    _debounce = null;
  }

  void resume() {
    if (_suspensions == 0) return;
    _suspensions--;
  }

  Future<void> watch(String folderPath) async {
    if (_path == folderPath && isWatching) return;
    await stop();

    if (!Directory(folderPath).existsSync()) {
      onError?.call(FileSystemException('Folder not found', folderPath));
      return;
    }

    _path = folderPath;
    _subscription = DirectoryWatcher(folderPath).events.listen(
      _handleEvent,
      onError: (Object error) => onError?.call(error),
      cancelOnError: false,
    );
  }

  void _handleEvent(WatchEvent event) {
    // Ignore churn from non-audio files (playlists, art, temp files).
    if (!isSupportedAudioFile(event.path)) return;
    // Dropped rather than deferred. Somebody is deliberately filling this
    // folder and has promised to rescan when they are done; remembering that
    // it changed would only produce a second, redundant scan behind theirs.
    if (isSuspended) return;
    _debounce?.cancel();
    _debounce = Timer(quietPeriod, _triggerRescan);
  }

  Future<void> _triggerRescan() async {
    if (_rescanRunning) {
      // A change arrived mid-scan; run once more when the current one ends.
      _rescanQueued = true;
      return;
    }
    _rescanRunning = true;
    try {
      await onChanged();
    } catch (error) {
      onError?.call(error);
    } finally {
      _rescanRunning = false;
      if (_rescanQueued) {
        _rescanQueued = false;
        unawaited(_triggerRescan());
      }
    }
  }

  Future<void> stop() async {
    _debounce?.cancel();
    _debounce = null;
    await _subscription?.cancel();
    _subscription = null;
    _path = null;
  }
}
