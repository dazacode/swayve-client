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

  bool get isWatching => _subscription != null;
  String? get watchedPath => _path;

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
