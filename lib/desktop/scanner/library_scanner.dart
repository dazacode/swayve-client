import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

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

/// A hash somebody else has already paid for.
///
/// Intake hashes every file it brings into the sandbox, to know a duplicate
/// when it sees one. The scan that follows would then hash all of them again,
/// because a moved file arrives at a path [KnownFile] has never heard of — so
/// setting up a 41 GB library reads 82 GB, and half of that reading learns
/// something already written down.
///
/// [size] is not decoration. A hint is only trusted when the file on disk is
/// still exactly the size it was when the hash was taken, which is the same
/// staleness test the scanner already applies to its own rows. It is not proof
/// — a file could be edited to the same length between the two passes — and
/// that is an acceptable risk for a hint consumed seconds later, by the same
/// session, with the folder watcher suspended. A hint from any other source
/// would not be.
typedef HashHint = ({int size, String hash});

/// Scans a music folder across every core the machine has.
///
/// Reading a library is dominated by one thing: SHA-256 over the audio bytes,
/// which is what lets a renamed or moved file keep its identity. On a real
/// library that is gigabytes of hashing, and on a single isolate it is minutes
/// of it, so the work is sharded across worker isolates and only the cheap
/// bookkeeping happens on the UI isolate.
///
/// The stages are deliberately separate:
///
/// * **Enumerate** — walk the folder and stat everything. Cheap, but it is
///   still disk I/O, so it runs off the UI isolate.
/// * **Triage** — decide which files actually changed. Pure computation on
///   already-gathered stat data, so it costs nothing and needs no isolate. A
///   rescan where nothing moved ends here, having spawned nothing at all.
/// * **Read** — hash and parse tags for the files that survived triage, spread
///   across workers.
class LibraryScanner {
  const LibraryScanner({this.maxWorkers});

  /// Overrides the worker count. Tests pin this so a scan is deterministic;
  /// production leaves it null and takes the machine's core count.
  final int? maxWorkers;

  /// Never more than this many workers, however many cores are available.
  /// Past this point the disk, not the CPU, is the limit, and the extra
  /// isolates only cost memory.
  static const _workerCeiling = 16;

  /// Fewest files worth handing to a worker of its own. Spawning an isolate
  /// costs more than hashing a couple of small files on one already running.
  static const _filesPerWorker = 8;

  Future<ScanResult> scan({
    required String folderPath,
    required String artworkDirPath,
    required Map<String, KnownFile> knownByPath,
    required Map<String, String> idByHash,
    Map<String, HashHint> hashHints = const {},
    Set<String> excludePaths = const {},
    void Function(ScanProgress progress)? onProgress,
  }) async {
    final found = await Isolate.run(() => _enumerate(folderPath, excludePaths));

    final issues = <ScanIssue>[...found.issues];
    final seenPaths = <String>{};
    final todo = <_Candidate>[];
    var unchanged = 0;

    for (final candidate in found.files) {
      if (candidate.size < 0) {
        issues.add(ScanIssue(candidate.path, 'Could not read file'));
        continue;
      }

      seenPaths.add(candidate.path);

      final known = knownByPath[candidate.path];
      if (known != null &&
          known.size == candidate.size &&
          known.modifiedMs == candidate.modifiedMs &&
          // A row indexed before quality data existed is re-read even though
          // the file itself hasn't moved, so an established library fills in
          // its own sample rates and bit depths on the next ordinary scan.
          known.hasSpec) {
        unchanged++;
        continue;
      }

      if (candidate.size == 0) {
        issues.add(ScanIssue(candidate.path, 'File is empty'));
        seenPaths.remove(candidate.path);
        continue;
      }

      todo.add(candidate);
    }

    if (todo.isEmpty) {
      return ScanResult(
        upserts: const [],
        seenPaths: seenPaths,
        unchanged: unchanged,
        issues: issues,
      );
    }

    final artworkDir = Directory(artworkDirPath);
    if (!artworkDir.existsSync()) artworkDir.createSync(recursive: true);

    final read = await _readAcrossWorkers(
      todo: todo,
      folderPath: folderPath,
      artworkDirPath: artworkDirPath,
      hashHints: hashHints,
      onProgress: onProgress,
    );

    issues.addAll(read.issues);
    for (final issue in read.issues) {
      // A file we could not read must not keep its database row alive; the row
      // is stale by definition and the caller deletes anything unseen.
      seenPaths.remove(issue.path);
    }

    // Identity is settled here rather than in the workers, so a worker never
    // needs the whole hash index shipped into it and two workers can never
    // mint conflicting ids for the same file.
    const uuid = Uuid();
    final upserts = <Track>[
      for (final track in read.tracks)
        track.copyWith(
          id:
              knownByPath[track.sourcePath]?.id ??
              idByHash[track.hash] ??
              uuid.v4(),
        ),
    ];

    return ScanResult(
      upserts: upserts,
      seenPaths: seenPaths,
      unchanged: unchanged,
      issues: issues,
    );
  }

  /// Spreads [todo] across workers and merges what they send back.
  Future<_ReadResult> _readAcrossWorkers({
    required List<_Candidate> todo,
    required String folderPath,
    required String artworkDirPath,
    required Map<String, HashHint> hashHints,
    required void Function(ScanProgress progress)? onProgress,
  }) async {
    final shards = _shard(todo);
    final port = ReceivePort();
    final completer = Completer<_ReadResult>();

    final tracks = <Track>[];
    final issues = <ScanIssue>[];
    var processed = 0;
    var finished = 0;
    var exited = 0;

    port.listen((message) {
      if (message is _Tick) {
        processed++;
        onProgress?.call(
          ScanProgress(
            processed: processed,
            total: todo.length,
            currentFile: message.name,
          ),
        );
      } else if (message is _WorkerResult) {
        tracks.addAll(message.tracks);
        issues.addAll(message.issues);
        if (++finished == shards.length && !completer.isCompleted) {
          completer.complete(_ReadResult(tracks, issues));
        }
      } else if (message is List) {
        // `onError` from a worker: [error, stackTrace], both already strings.
        if (!completer.isCompleted) {
          completer.completeError(
            StateError('Scan worker failed: ${message.first}'),
            StackTrace.current,
          );
        }
      } else if (message == null) {
        // `onExit`. Results always arrive first, so an exit that outruns them
        // means the worker died without reporting.
        if (++exited == shards.length &&
            finished < shards.length &&
            !completer.isCompleted) {
          completer.completeError(
            StateError('A scan worker stopped before reporting'),
            StackTrace.current,
          );
        }
      }
    });

    final spawned = <Isolate>[];
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    try {
      for (final shard in shards) {
        spawned.add(
          await Isolate.spawn(
            _workerEntryPoint,
            _WorkerRequest(
              files: shard,
              folderPath: folderPath,
              artworkDirPath: artworkDirPath,
              hashHints: hashHints,
              nowMs: nowMs,
              sendPort: port.sendPort,
            ),
            onError: port.sendPort,
            onExit: port.sendPort,
            errorsAreFatal: true,
          ),
        );
      }
      return await completer.future;
    } finally {
      for (final isolate in spawned) {
        isolate.kill(priority: Isolate.beforeNextEvent);
      }
      port.close();
    }
  }

  /// Balances shards by total bytes rather than file count.
  ///
  /// Hashing time tracks bytes, and a library mixes 3 MB MP3s with 60 MB FLACs,
  /// so an even split of *files* would leave one worker still grinding through
  /// the big ones long after the rest had finished. Largest-first into whichever
  /// worker is currently lightest gets every worker finishing together.
  List<List<_Candidate>> _shard(List<_Candidate> todo) {
    final count = _workerCountFor(todo.length);
    final shards = List.generate(count, (_) => <_Candidate>[]);
    if (count == 1) {
      shards.first.addAll(todo);
      return shards;
    }

    final loads = List<int>.filled(count, 0);
    final ordered = [...todo]..sort((a, b) => b.size.compareTo(a.size));
    for (final candidate in ordered) {
      var lightest = 0;
      for (var i = 1; i < count; i++) {
        if (loads[i] < loads[lightest]) lightest = i;
      }
      shards[lightest].add(candidate);
      loads[lightest] += candidate.size;
    }

    return shards;
  }

  int _workerCountFor(int fileCount) {
    final ceiling =
        maxWorkers ?? Platform.numberOfProcessors.clamp(1, _workerCeiling);
    final worthwhile = (fileCount / _filesPerWorker).ceil();
    return math.max(1, math.min(ceiling, worthwhile));
  }
}

/// A file on disk, with the stat data triage needs.
typedef _Candidate = ({String path, int size, int modifiedMs});

class _Enumeration {
  const _Enumeration(this.files, this.issues);

  final List<_Candidate> files;
  final List<ScanIssue> issues;
}

class _ReadResult {
  const _ReadResult(this.tracks, this.issues);

  /// Tracks with everything filled in except [Track.id], which the caller
  /// assigns once it can see every hash at once.
  final List<Track> tracks;
  final List<ScanIssue> issues;
}

/// Walks the music folder, collecting audio files and their stat data.
///
/// An unreadable subfolder is reported and stepped over rather than being
/// allowed to abort the whole scan — one permission-denied directory should not
/// cost the user their library.
Future<_Enumeration> _enumerate(
  String folderPath,
  Set<String> excludePaths,
) async {
  final root = Directory(folderPath);
  if (!root.existsSync()) {
    throw FileSystemException('Music folder not found', folderPath);
  }

  // Folders the app keeps inside the library folder for its own purposes, and
  // which are emphatically not part of somebody's music. Cleanup's quarantine
  // is the one that matters: it holds the losing copies of duplicates under
  // their own extension, and a scan that walked back into it would re-import
  // every file that was just tidied away — and the phone would download them
  // all over again. Cleanup already stores them under a `.quarantined` suffix
  // that `isSupportedAudioFile` rejects, so this is the second of two locks on
  // the same door; the first one is a naming convention, and naming
  // conventions are exactly what a later refactor forgets.
  final excluded = excludePaths
      .map((path) => p.normalize(path).toLowerCase())
      .toSet();

  final files = <_Candidate>[];
  final issues = <ScanIssue>[];

  final entities = root.list(recursive: true, followLinks: false).handleError((
    Object error,
  ) {
    final path = error is FileSystemException ? error.path : null;
    issues.add(
      ScanIssue(
        path ?? folderPath,
        error is FileSystemException
            ? (error.osError?.message ?? error.message)
            : error.toString(),
      ),
    );
  }, test: (error) => error is FileSystemException);

  await for (final entity in entities) {
    if (entity is! File) continue;
    if (!isSupportedAudioFile(entity.path)) continue;
    if (p.basename(entity.path).startsWith('.')) continue;
    if (excluded.isNotEmpty) {
      final path = p.normalize(entity.path).toLowerCase();
      if (excluded.any((dir) => p.isWithin(dir, path))) continue;
    }

    try {
      final stat = entity.statSync();
      files.add((
        path: entity.path,
        size: stat.size,
        modifiedMs: stat.modified.millisecondsSinceEpoch,
      ));
    } catch (_) {
      // Flagged with a negative size; triage turns it into an issue.
      files.add((path: entity.path, size: -1, modifiedMs: 0));
    }
  }

  // Deterministic order keeps "recently added" sensible on first import.
  files.sort((a, b) => a.path.compareTo(b.path));
  return _Enumeration(files, issues);
}

class _WorkerRequest {
  const _WorkerRequest({
    required this.files,
    required this.folderPath,
    required this.artworkDirPath,
    required this.hashHints,
    required this.nowMs,
    required this.sendPort,
  });

  final List<_Candidate> files;
  final String folderPath;
  final String artworkDirPath;

  /// Hashes already measured elsewhere. Empty for an ordinary rescan.
  final Map<String, HashHint> hashHints;

  /// One timestamp for the whole scan, so "recently added" orders by the run
  /// rather than by which worker happened to reach a file first.
  final int nowMs;

  final SendPort sendPort;
}

class _Tick {
  const _Tick(this.name);

  final String name;
}

class _WorkerResult {
  const _WorkerResult(this.tracks, this.issues);

  final List<Track> tracks;
  final List<ScanIssue> issues;
}

Future<void> _workerEntryPoint(_WorkerRequest request) async {
  final tracks = <Track>[];
  final issues = <ScanIssue>[];
  final artworkDir = Directory(request.artworkDirPath);
  final dateAdded = DateTime.fromMillisecondsSinceEpoch(request.nowMs);

  for (final candidate in request.files) {
    final file = File(candidate.path);
    request.sendPort.send(_Tick(p.basename(candidate.path)));

    try {
      // A hint is taken only when the file is still the size it was measured
      // at. Tags are read either way: parsing a header is cheap, where the
      // hash is a read of every byte in the file and is the whole cost being
      // avoided here.
      final hint = request.hashHints[candidate.path];
      final hash = hint != null && hint.size == candidate.size
          ? hint.hash
          : await hashFile(file);
      final metadata = extractMetadata(file, libraryRoot: request.folderPath);

      final albumKey = Track.albumKeyFor(metadata.albumArtist, metadata.album);
      final artworkPath = _writeArtwork(
        artworkDir: artworkDir,
        albumKey: albumKey,
        bytes: metadata.artwork,
      );

      tracks.add(
        Track(
          // The coordinator replaces this once it can match hashes against the
          // whole library.
          id: '',
          hash: hash,
          title: metadata.title,
          artist: metadata.artist,
          albumArtist: metadata.albumArtist,
          album: metadata.album,
          trackNumber: metadata.trackNumber,
          discNumber: metadata.discNumber,
          year: metadata.year,
          genre: metadata.genre,
          duration: metadata.duration,
          format: p
              .extension(candidate.path)
              .replaceFirst('.', '')
              .toLowerCase(),
          fileSize: candidate.size,
          sourcePath: candidate.path,
          artworkPath: artworkPath,
          dateAdded: dateAdded,
          lastModified: DateTime.fromMillisecondsSinceEpoch(
            candidate.modifiedMs,
          ),
          syncState: SyncState.downloaded,
          spec: metadata.spec,
        ),
      );
    } catch (error) {
      issues.add(ScanIssue(candidate.path, _describeError(error)));
    }
  }

  request.sendPort.send(_WorkerResult(tracks, issues));
}

/// Writes cover art once per album and returns its path.
///
/// Several workers reach the same album at the same time, so the bytes go to a
/// private temporary file and are moved into place in one step. A worker that
/// loses the race simply adopts the copy that won: the file is content-addressed
/// by album key, so every racer was writing the same picture anyway.
String? _writeArtwork({
  required Directory artworkDir,
  required String albumKey,
  required List<int>? bytes,
}) {
  final target = File(p.join(artworkDir.path, '${cacheKeyFor(albumKey)}.img'));
  if (target.existsSync()) return target.path;
  if (bytes == null || bytes.isEmpty) return null;

  final temp = File('${target.path}.$pid.${_tempCounter++}.tmp');
  try {
    temp.writeAsBytesSync(bytes, flush: true);
    try {
      temp.renameSync(target.path);
    } on FileSystemException {
      _deleteQuietly(temp);
      return target.existsSync() ? target.path : null;
    }
    return target.path;
  } catch (_) {
    // Artwork is a nicety; a failure here must not fail the import.
    _deleteQuietly(temp);
    return null;
  }
}

var _tempCounter = 0;

void _deleteQuietly(File file) {
  try {
    if (file.existsSync()) file.deleteSync();
  } catch (_) {
    // Nothing useful to do — it is a temporary file in a cache directory.
  }
}

String _describeError(Object error) {
  if (error is FileSystemException) {
    return error.osError?.message ?? error.message;
  }
  return error.toString();
}
