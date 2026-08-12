import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/models/track.dart';
import '../../core/utils/file_hash.dart';
import 'metadata_extractor.dart';

/// A file the scanner could not import, surfaced to the user rather than
/// swallowed.
class ScanIssue {
  const ScanIssue(this.path, this.reason);

  final String path;
  final String reason;
}

/// Live progress while a scan runs.
class ScanProgress {
  const ScanProgress({
    required this.processed,
    required this.total,
    this.currentFile,
  });

  final int processed;
  final int total;
  final String? currentFile;

  double? get fraction => total == 0 ? null : processed / total;
}

/// Everything a scan produced.
class ScanResult {
  const ScanResult({
    required this.upserts,
    required this.seenPaths,
    required this.unchanged,
    required this.issues,
  });

  /// New or changed tracks that must be written to the database.
  final List<Track> upserts;

  /// Every audio file path found this run. Rows pointing at any other path are
  /// stale and get deleted by the caller.
  final Set<String> seenPaths;

  /// How many files were skipped because they hadn't changed.
  final int unchanged;

  final List<ScanIssue> issues;

  bool get hasChanges => upserts.isNotEmpty;
}

/// What the database already knows about a path, passed into the isolate.
typedef KnownFile = ({
  String id,
  int size,
  int modifiedMs,
  String hash,
  bool hasSpec,
});

/// Scans a music folder on a background isolate.
///
/// Hashing and tag parsing are both CPU/IO heavy, so they never run on the UI
/// isolate. Files whose size and modification time are unchanged are skipped
/// entirely, which makes rescans of a large library nearly free.
class LibraryScanner {
  const LibraryScanner();

  Future<ScanResult> scan({
    required String folderPath,
    required String artworkDirPath,
    required Map<String, KnownFile> knownByPath,
    required Map<String, String> idByHash,
    void Function(ScanProgress progress)? onProgress,
  }) async {
    final receivePort = ReceivePort();
    final completer = Completer<ScanResult>();

    final request = _ScanRequest(
      folderPath: folderPath,
      artworkDirPath: artworkDirPath,
      knownByPath: knownByPath,
      idByHash: idByHash,
      sendPort: receivePort.sendPort,
    );

    late final Isolate isolate;
    receivePort.listen((message) {
      if (message is ScanProgress) {
        onProgress?.call(message);
      } else if (message is ScanResult) {
        if (!completer.isCompleted) completer.complete(message);
        receivePort.close();
      } else if (message is _ScanFailure) {
        if (!completer.isCompleted) {
          completer.completeError(message.error, message.stackTrace);
        }
        receivePort.close();
      }
    });

    try {
      isolate = await Isolate.spawn(_scanEntryPoint, request);
    } catch (error, stack) {
      receivePort.close();
      return Future.error(error, stack);
    }

    try {
      return await completer.future;
    } finally {
      isolate.kill(priority: Isolate.beforeNextEvent);
    }
  }
}

class _ScanRequest {
  const _ScanRequest({
    required this.folderPath,
    required this.artworkDirPath,
    required this.knownByPath,
    required this.idByHash,
    required this.sendPort,
  });

  final String folderPath;
  final String artworkDirPath;
  final Map<String, KnownFile> knownByPath;
  final Map<String, String> idByHash;
  final SendPort sendPort;
}

class _ScanFailure {
  const _ScanFailure(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}

Future<void> _scanEntryPoint(_ScanRequest request) async {
  try {
    final result = await _performScan(request);
    request.sendPort.send(result);
  } catch (error, stack) {
    request.sendPort.send(_ScanFailure(error.toString(), stack));
  }
}

Future<ScanResult> _performScan(_ScanRequest request) async {
  const uuid = Uuid();
  final upserts = <Track>[];
  final issues = <ScanIssue>[];
  final seenPaths = <String>{};
  var unchanged = 0;

  final root = Directory(request.folderPath);
  if (!root.existsSync()) {
    throw FileSystemException('Music folder not found', request.folderPath);
  }

  final files = <File>[];
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    if (!isSupportedAudioFile(entity.path)) continue;
    if (p.basename(entity.path).startsWith('.')) continue;
    files.add(entity);
  }

  // Deterministic order keeps "recently added" sensible on first import.
  files.sort((a, b) => a.path.compareTo(b.path));

  final artworkDir = Directory(request.artworkDirPath);
  if (!artworkDir.existsSync()) artworkDir.createSync(recursive: true);

  final now = DateTime.now();
  var processed = 0;

  for (final file in files) {
    processed++;
    if (processed % 5 == 0 || processed == files.length) {
      request.sendPort.send(ScanProgress(
        processed: processed,
        total: files.length,
        currentFile: p.basename(file.path),
      ));
    }

    FileStat stat;
    try {
      stat = file.statSync();
    } catch (error) {
      issues.add(ScanIssue(file.path, 'Could not read file: $error'));
      continue;
    }

    seenPaths.add(file.path);

    final known = request.knownByPath[file.path];
    if (known != null &&
        known.size == stat.size &&
        known.modifiedMs == stat.modified.millisecondsSinceEpoch &&
        // A row indexed before quality data existed is re-read even though the
        // file itself hasn't moved, so an established library fills in its own
        // sample rates and bit depths on the next ordinary scan.
        known.hasSpec) {
      unchanged++;
      continue;
    }

    if (stat.size == 0) {
      issues.add(ScanIssue(file.path, 'File is empty'));
      seenPaths.remove(file.path);
      continue;
    }

    try {
      final hash = await hashFile(file);
      final metadata = extractMetadata(file, libraryRoot: request.folderPath);

      final albumKey = Track.albumKeyFor(metadata.albumArtist, metadata.album);
      final artworkPath = _writeArtwork(
        artworkDir: artworkDir,
        albumKey: albumKey,
        bytes: metadata.artwork,
      );

      // Preserve identity across renames: same bytes means same track.
      final id = known?.id ?? request.idByHash[hash] ?? uuid.v4();

      upserts.add(Track(
        id: id,
        hash: hash,
        title: metadata.title,
        artist: metadata.artist,
        albumArtist: metadata.albumArtist,
        album: metadata.album,
        trackNumber: metadata.trackNumber,
        discNumber: metadata.discNumber,
        duration: metadata.duration,
        format: p.extension(file.path).replaceFirst('.', '').toLowerCase(),
        fileSize: stat.size,
        sourcePath: file.path,
        artworkPath: artworkPath,
        dateAdded: now,
        lastModified: stat.modified,
        syncState: SyncState.downloaded,
        spec: metadata.spec,
      ));
    } catch (error) {
      issues.add(ScanIssue(file.path, _describeError(error)));
      seenPaths.remove(file.path);
    }
  }

  return ScanResult(
    upserts: upserts,
    seenPaths: seenPaths,
    unchanged: unchanged,
    issues: issues,
  );
}

/// Writes cover art once per album and returns its path.
String? _writeArtwork({
  required Directory artworkDir,
  required String albumKey,
  required List<int>? bytes,
}) {
  final target = File(p.join(artworkDir.path, '${cacheKeyFor(albumKey)}.img'));
  if (target.existsSync()) return target.path;
  if (bytes == null || bytes.isEmpty) return null;

  try {
    target.writeAsBytesSync(bytes, flush: true);
    return target.path;
  } catch (_) {
    // Artwork is a nicety; a failure here must not fail the import.
    return null;
  }
}

String _describeError(Object error) {
  if (error is FileSystemException) {
    return error.osError?.message ?? error.message;
  }
  return error.toString();
}
