import 'dart:convert';
import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;

import '../../core/models/intake.dart';
import '../../core/models/track.dart';
import 'copy_ranking.dart';

/// Refused work. Thrown rather than returned because every case is the same
/// case: something asked this to touch a file it has no business touching, and
/// there is no partial answer to give.
class CleanupException implements Exception {
  CleanupException(this.message);

  final String message;

  @override
  String toString() => 'CleanupException: $message';
}

/// Why a file is being proposed for removal.
enum CleanupIssue {
  /// The same bytes, filed in two places. The commonest result of merging five
  /// folders, and a live bug rather than a tidiness problem: the scanner mints
  /// a fresh id per path, so one song in two folders becomes two library
  /// entries and the phone downloads both.
  exactDuplicate,

  /// The same recording in two encodings — the MP3 and the FLAC, 128 and 320.
  nearDuplicate,

  /// Nothing playable: zero bytes, no readable headers, or no length.
  broken,
}

/// One decision: what to keep, what to remove, and the sentence explaining it.
class CleanupGroup {
  const CleanupGroup({
    required this.issue,
    required this.keep,
    required this.remove,
    required this.reason,
    required this.bytes,
    this.rule,
  });

  final CleanupIssue issue;

  /// The copy that survives. Null for [CleanupIssue.broken], where there is no
  /// good copy to point at — the file is simply not music.
  final Track? keep;

  final List<Track> remove;

  /// Shown next to the row. "Kept the FLAC", "The file is empty".
  final String reason;

  /// Which rung of the ranking settled it, for a screen that wants to group by
  /// reason without reading English. Null for broken files, which were never
  /// ranked against anything.
  final KeepRule? rule;

  /// Bytes this group would give back, measured on disk at analysis time
  /// rather than taken from the index — a file edited since the last scan has
  /// a stale length in its row, and a plan that promises megabytes nobody gets
  /// is worse than one that promises none.
  final int bytes;
}

/// Everything cleanup would do, and nothing it has done.
///
/// Produced whole and handed back for someone to look at. Nothing here has
/// touched a file; [CleanupService.quarantine] is the only thing that does, and
/// it takes one of these as its argument precisely so the thing shown on screen
/// and the thing carried out cannot drift apart.
class CleanupPlan {
  const CleanupPlan({
    required this.groups,
    required this.intakeMode,
    required this.considered,
    required this.outsideSandbox,
  });

  final List<CleanupGroup> groups;

  /// How the music got into the sandbox, as the caller reported it.
  ///
  /// Not read from the database here on purpose. The caller ran the intake and
  /// knows; a service that went looking would be inferring an answer somebody
  /// already has, and would then be tempted to write the warning too. It should
  /// not — the warning is a sentence about somebody's music collection and
  /// belongs where the words live.
  final IntakeMode intakeMode;

  /// Tracks that were actually examined: inside the sandbox, with a file.
  final int considered;

  /// Rows pointing somewhere outside the sandbox, passed over untouched.
  ///
  /// Counted rather than silently dropped, because a plan that examined four of
  /// a library's four thousand songs should say so rather than reporting that
  /// the library is clean.
  final int outsideSandbox;

  /// True when the sandbox holds the only copy, so every removal here is the
  /// last one. After a copy every original is still where it always was.
  bool get sandboxHoldsOnlyCopy => intakeMode == IntakeMode.move;

  bool get isEmpty => groups.isEmpty;

  /// What emptying the quarantine afterwards would give back. One of the two
  /// numbers somebody is actually deciding about.
  int get bytesReclaimed =>
      groups.fold(0, (total, group) => total + group.bytes);

  /// How many library entries would collapse. The other one.
  int get entriesRemoved =>
      groups.fold(0, (total, group) => total + group.remove.length);

  /// Entries the library would be left holding.
  int get entriesAfter => considered - entriesRemoved;

  /// Every track the plan proposes to move, in group order.
  Iterable<Track> get doomed => groups.expand((group) => group.remove);

  List<CleanupGroup> groupsOf(CleanupIssue issue) =>
      groups.where((group) => group.issue == issue).toList();

  int entriesRemovedBy(CleanupIssue issue) => groups
      .where((group) => group.issue == issue)
      .fold(0, (total, group) => total + group.remove.length);

  int bytesReclaimedBy(CleanupIssue issue) => groups
      .where((group) => group.issue == issue)
      .fold(0, (total, group) => total + group.bytes);
}

/// One file sitting in the quarantine, and where it came from.
class QuarantineEntry {
  const QuarantineEntry({
    required this.id,
    required this.originalPath,
    required this.storedPath,
    required this.size,
    required this.issue,
    required this.reason,
    required this.at,
    this.trackId,
    this.hash,
  });

  /// Stable handle for [CleanupService.restore]. Assigned from a counter in the
  /// manifest rather than from the hash: exact duplicates share a hash, which
  /// is the whole reason they are here, so a hash makes a poor identifier for
  /// the very rows this feature exists to hold.
  final String id;

  /// Where the file was, and where restoring puts it back. After the move this
  /// is the only surviving record of it.
  final String originalPath;

  final String storedPath;
  final int size;
  final CleanupIssue issue;

  /// The sentence the plan showed when this was proposed, kept so the
  /// quarantine can explain itself weeks later.
  final String reason;

  final DateTime at;
  final String? trackId;
  final String? hash;

  Map<String, Object?> toJson() => {
    'id': id,
    'originalPath': originalPath,
    'storedPath': storedPath,
    'size': size,
    'issue': issue.name,
    'reason': reason,
    'at': at.millisecondsSinceEpoch,
    'trackId': trackId,
    'hash': hash,
  };

  static QuarantineEntry fromJson(Map<String, Object?> json) => QuarantineEntry(
    id: json['id'] as String,
    originalPath: json['originalPath'] as String,
    storedPath: json['storedPath'] as String,
    size: (json['size'] as int?) ?? 0,
    issue: CleanupIssue.values.firstWhere(
      (value) => value.name == json['issue'],
      orElse: () => CleanupIssue.exactDuplicate,
    ),
    reason: (json['reason'] as String?) ?? '',
    at: DateTime.fromMillisecondsSinceEpoch((json['at'] as int?) ?? 0),
    trackId: json['trackId'] as String?,
    hash: json['hash'] as String?,
  );
}

/// A file the operation would not or could not touch, and why.
class CleanupFailure {
  const CleanupFailure(this.path, this.reason);

  final String path;
  final String reason;
}

/// What moving into quarantine actually achieved.
class QuarantineResult {
  const QuarantineResult({required this.moved, required this.failures});

  final List<QuarantineEntry> moved;
  final List<CleanupFailure> failures;

  int get bytes => moved.fold(0, (total, entry) => total + entry.size);
}

/// What restoring actually achieved.
class RestoreResult {
  const RestoreResult({required this.restored, required this.failures});

  final List<QuarantineEntry> restored;
  final List<CleanupFailure> failures;
}

/// Whether the metadata reader can open a file at all.
///
/// Injected so tests can decide the answer, and so a caller with a very large
/// library can decline the check: it is the one part of analysis that opens
/// every file, and everything else runs off the index and a `stat`.
typedef AudioReadableProbe = bool Function(File file);

/// Finds what is worth removing from the sandbox, and carries it out
/// reversibly.
///
/// Two halves that never mix. [analyse] reads and decides and touches nothing;
/// [quarantine] takes the plan it produced and moves files. Anything that looks
/// like a shortcut between them — "just delete the obvious duplicates" — would
/// be the app destroying music without a person having read a sentence about
/// it, which is the one thing this feature must never be able to do.
///
/// Every path is checked against the sandbox before it is touched, including
/// paths that came back out of the quarantine's own manifest. That file lives
/// on disk in a folder the user can open, so it is input like any other.
class CleanupService {
  CleanupService({required this.sandbox, AudioReadableProbe? readable})
    : _readable = readable ?? _headerReadable;

  /// The one folder this app owns. Nothing outside it is ever written, moved or
  /// deleted, and that constraint is what makes cleanup safe enough to offer.
  final Directory sandbox;

  final AudioReadableProbe _readable;

  /// Where losers go instead of being deleted.
  ///
  /// A plain, visible folder inside the sandbox rather than the Windows Recycle
  /// Bin, and that is a deliberate improvement rather than a compromise. The
  /// Recycle Bin needs `SHFileOperationW` over FFI — a win32 dependency this
  /// project does not have and should not acquire for one call — and it would
  /// put the app's undo somewhere the app cannot see, so "put those back" would
  /// become "open Explorer and find them yourself". Here it is reversible from
  /// inside the app, needs no native code, and keeps the promise that cleanup
  /// only ever touches the app's own folder.
  ///
  /// What it costs: the space stays spent until somebody empties it. A cleanup
  /// that promises to reclaim 12 GB reclaims nothing at all until [empty] runs,
  /// and any screen showing that number owes the user the same sentence.
  Directory get quarantineDir =>
      Directory(p.join(sandbox.path, 'Swayve Quarantine'));

  File get _manifestFile => File(p.join(quarantineDir.path, 'manifest.json'));

  Directory get _payloadDir => Directory(p.join(quarantineDir.path, 'files'));

  // ------------------------------------------------------------ containment

  /// True when [path] is the sandbox itself or something beneath it.
  ///
  /// Canonicalised on both sides rather than compared as strings: `p.canonicalize`
  /// makes the path absolute, folds `..` away and lowercases on Windows, so
  /// `C:\Music\..\Secrets\thesis.doc` is recognised for what it is rather than
  /// for what it spells. Symlinks and junctions are resolved too when the thing
  /// exists, because a junction inside the sandbox pointing at `C:\Windows` is
  /// the one way a purely textual check can be walked straight out of.
  bool isInsideSandbox(String path) => _isWithin(sandbox.path, path);

  bool _isInQuarantine(String path) => _isWithin(quarantineDir.path, path);

  static bool _isWithin(String root, String path) {
    if (path.trim().isEmpty) return false;
    final canonicalRoot = p.canonicalize(_resolveLinks(root));
    final canonicalPath = p.canonicalize(_resolveLinks(path));
    if (canonicalPath == canonicalRoot) return true;
    return p.isWithin(canonicalRoot, canonicalPath);
  }

  /// The real location of [path], whether or not anything is there yet.
  ///
  /// A path that exists answers for itself. A path that does not — a restore
  /// target, a move destination — is answered by its deepest ancestor that
  /// does, with the remainder put back on the end. That second half used to be
  /// "return the path as written", and it was wrong twice.
  ///
  /// It was wrong about safety, which is what this method exists for. A
  /// destination inside a symlinked folder is a destination outside the
  /// sandbox: with `music/backup` linked to `C:\Windows`, the unwritten file
  /// `music/backup/kernel32.dll` spelled its way past the guard because
  /// nothing was there to resolve. Every existing component on the way is now
  /// resolved, so the link is followed before the judgement is made.
  ///
  /// And it was wrong about ordinary paths on any system where the temporary
  /// or home directory is itself a link — macOS puts `/var` behind
  /// `/private/var`. The root exists, so it resolved; an unwritten path
  /// underneath it did not, so the two were compared in different namespaces
  /// and *nothing* was ever inside the sandbox. On Windows, where these
  /// folders are real directories, it happened to agree.
  static String _resolveLinks(String path) {
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        final entity = type == FileSystemEntityType.directory
            ? Directory(path)
            : File(path);
        return entity.resolveSymbolicLinksSync();
      }
    } catch (_) {
      // Unreadable, or a broken link. Fall back to the literal path, which
      // `canonicalize` will still strip of `..` before it is judged.
      return path;
    }

    // Nothing there. Walk up to something that is.
    final absolute = p.absolute(p.normalize(path));
    final parent = p.dirname(absolute);
    // `dirname` of a root is the root, which is where the recursion stops.
    if (parent == absolute) return absolute;
    return p.join(_resolveLinks(parent), p.basename(absolute));
  }

  /// Refuses anything outside the sandbox. The guard the whole feature rests on.
  void _requireInsideSandbox(String path, String verb) {
    if (isInsideSandbox(path)) return;
    throw CleanupException(
      'Refusing to $verb a file outside the library folder: $path',
    );
  }

  // --------------------------------------------------------------- analysis

  /// Works out what is worth removing. Touches nothing.
  ///
  /// [tracks] is handed in rather than read from the database so that this can
  /// be run over a selection — one album, one folder — without the service
  /// needing a query for every way somebody might want to narrow it down.
  Future<CleanupPlan> analyse({
    required List<Track> tracks,
    required IntakeMode intakeMode,
    Duration nearDuplicateTolerance = const Duration(seconds: 2),
    bool findNearDuplicates = true,
  }) async {
    final candidates = <Track>[];
    var outside = 0;

    for (final track in tracks) {
      final path = track.sourcePath;
      if (path == null) continue;
      if (!isInsideSandbox(path)) {
        outside++;
        continue;
      }
      // Files already in quarantine are not in the library's way and must not
      // be proposed for removal a second time.
      if (_isInQuarantine(path)) continue;
      candidates.add(track);
    }

    final sizes = <String, int>{};
    final groups = <CleanupGroup>[];
    final healthy = <Track>[];

    for (final track in candidates) {
      final broken = _brokenReason(track, sizes);
      if (broken == null) {
        healthy.add(track);
        continue;
      }
      groups.add(
        CleanupGroup(
          issue: CleanupIssue.broken,
          keep: null,
          remove: [track],
          reason: broken,
          bytes: sizes[track.id] ?? 0,
        ),
      );
    }

    final survivors = <Track>[];
    for (final copies in _groupByHash(healthy)) {
      if (copies.length == 1) {
        survivors.add(copies.single);
        continue;
      }
      final ranked = rankCopies(copies);
      survivors.add(ranked.keep);
      groups.add(
        CleanupGroup(
          issue: CleanupIssue.exactDuplicate,
          keep: ranked.keep,
          remove: ranked.discard,
          reason: ranked.reason,
          rule: ranked.rule,
          bytes: _sumSizes(ranked.discard, sizes),
        ),
      );
    }

    if (findNearDuplicates) {
      for (final cluster in _nearDuplicateClusters(
        survivors,
        nearDuplicateTolerance,
      )) {
        final ranked = rankCopies(cluster);
        groups.add(
          CleanupGroup(
            issue: CleanupIssue.nearDuplicate,
            keep: ranked.keep,
            remove: ranked.discard,
            reason: ranked.reason,
            rule: ranked.rule,
            bytes: _sumSizes(ranked.discard, sizes),
          ),
        );
      }
    }

    // Biggest first within each kind, so the rows worth reading are at the top
    // and the order is the same every time the plan is recomputed.
    groups.sort((a, b) {
      final byIssue = a.issue.index.compareTo(b.issue.index);
      if (byIssue != 0) return byIssue;
      final byBytes = b.bytes.compareTo(a.bytes);
      if (byBytes != 0) return byBytes;
      return (a.remove.first.sourcePath ?? a.remove.first.id).compareTo(
        b.remove.first.sourcePath ?? b.remove.first.id,
      );
    });

    return CleanupPlan(
      groups: groups,
      intakeMode: intakeMode,
      considered: candidates.length,
      outsideSandbox: outside,
    );
  }

  /// Why this file is not music, or null when it is.
  ///
  /// Ordered cheapest first. The reader is asked last and only about files that
  /// have survived everything else, because it is the only check here that
  /// opens the file at all.
  String? _brokenReason(Track track, Map<String, int> sizes) {
    final file = File(track.sourcePath!);
    int size;
    try {
      final stat = file.statSync();
      if (stat.type == FileSystemEntityType.notFound) {
        sizes[track.id] = 0;
        return 'The file is no longer on disk.';
      }
      size = stat.size;
    } catch (_) {
      sizes[track.id] = 0;
      return 'The file cannot be read.';
    }

    sizes[track.id] = size;
    if (size == 0) return 'The file is empty — zero bytes.';
    if (track.duration <= Duration.zero) {
      return 'No audio: the file reports no length.';
    }
    if (!_readable(file)) {
      return 'Nothing here can be read as audio.';
    }
    return null;
  }

  int _sumSizes(List<Track> tracks, Map<String, int> sizes) => tracks.fold(
    0,
    (total, track) => total + (sizes[track.id] ?? track.fileSize),
  );

  List<List<Track>> _groupByHash(List<Track> tracks) {
    final byHash = <String, List<Track>>{};
    for (final track in tracks) {
      byHash.putIfAbsent(track.hash, () => []).add(track);
    }
    return byHash.values.toList();
  }

  /// Sets of two or more files that look like the same recording.
  ///
  /// Deliberately conservative at every step, because a false positive here is
  /// not an untidy list — it is the app proposing to destroy a song somebody
  /// wanted. A group has to survive three separate filters: a normalised
  /// artist *and* title that both mean something, durations inside the
  /// tolerance, and at least two distinct sets of bytes.
  List<List<Track>> _nearDuplicateClusters(
    List<Track> tracks,
    Duration tolerance,
  ) {
    final byKey = <RecordingKey, List<Track>>{};
    for (final track in tracks) {
      final key = recordingKeyFor(track);
      if (!key.isUsable) continue;
      // A zero-length track would sit within tolerance of every other
      // zero-length track, which is how one bad tag turns into a proposal to
      // delete forty songs. Those files are already in the broken list.
      if (track.duration <= Duration.zero) continue;
      byKey.putIfAbsent(key, () => []).add(track);
    }

    final clusters = <List<Track>>[];
    for (final copies in byKey.values) {
      if (copies.length < 2) continue;
      for (final cluster in _clusterByDuration(copies, tolerance)) {
        if (cluster.length < 2) continue;
        // Identical bytes are an exact duplicate and were collapsed already;
        // reaching here with one hash means the same file was listed twice.
        if (cluster.map((t) => t.hash).toSet().length < 2) continue;
        clusters.add(cluster);
      }
    }
    return clusters;
  }

  /// Groups by duration, measuring every member against the cluster's anchor.
  ///
  /// Chaining — comparing each track to the one before it — would let a
  /// sequence of songs 1.9 seconds apart drift a thirty-second span into a
  /// single group, and the two ends of it are plainly not the same recording.
  /// Anchoring costs a few missed matches at the edges and cannot do that.
  List<List<Track>> _clusterByDuration(List<Track> tracks, Duration tolerance) {
    final ordered = [...tracks]
      ..sort((a, b) => a.duration.compareTo(b.duration));
    final clusters = <List<Track>>[];
    for (final track in ordered) {
      final open = clusters.isEmpty ? null : clusters.last;
      if (open != null &&
          (track.duration - open.first.duration).abs() <= tolerance) {
        open.add(track);
      } else {
        clusters.add([track]);
      }
    }
    return clusters;
  }

  // ------------------------------------------------------------- quarantine

  /// Moves everything [plan] condemns into the quarantine.
  ///
  /// The manifest is written before a single file moves, for the same reason
  /// the intake journal is: from that instant the record of what should have
  /// happened is at least as complete as what has, so a crash can only ever
  /// leave a row describing a move that did not happen — which is checkable
  /// against the disk. The other order produces files with no record of where
  /// they came from, and nothing can check that.
  Future<QuarantineResult> quarantine(CleanupPlan plan) async {
    final doomed = plan.doomed.toList();
    if (doomed.isEmpty) {
      return const QuarantineResult(moved: [], failures: []);
    }

    await _payloadDir.create(recursive: true);
    final existing = await readManifest();
    var nextId = _highestId(existing) + 1;

    final planned = <QuarantineEntry>[];
    final failures = <CleanupFailure>[];
    final now = DateTime.now();

    for (final group in plan.groups) {
      for (final track in group.remove) {
        final source = track.sourcePath;
        if (source == null) continue;
        _requireInsideSandbox(source, 'quarantine');
        if (_isInQuarantine(source)) continue;

        final id = nextId.toString().padLeft(6, '0');
        nextId++;
        planned.add(
          QuarantineEntry(
            id: id,
            originalPath: source,
            // The stored name ends in `.quarantined` rather than `.mp3`, and that
            // is load-bearing: the quarantine sits inside the sandbox, and the
            // scanner walks the sandbox. Under its own extension the next scan
            // would march every one of these straight back into the library and
            // the phone would download them again. An extension the scanner does
            // not recognise costs nothing and cannot be got wrong; hiding the
            // folder was the alternative, and the scanner only skips files whose
            // own name starts with a dot, not files inside such a folder.
            storedPath: p.join(
              _payloadDir.path,
              '$id - ${_safeName(p.basename(source))}.quarantined',
            ),
            size: _sizeOnDisk(source),
            issue: group.issue,
            reason: group.reason,
            at: now,
            trackId: track.id,
            hash: track.hash,
          ),
        );
      }
    }

    await _writeManifest([...existing, ...planned]);

    final moved = <QuarantineEntry>[];
    for (final entry in planned) {
      final source = File(entry.originalPath);
      try {
        if (!source.existsSync()) {
          // A row pointing at nothing. There is no file to hold, and inventing
          // a quarantine entry for it would offer a restore that cannot work.
          failures.add(
            CleanupFailure(entry.originalPath, 'The file was already gone.'),
          );
          continue;
        }
        await _moveFile(source, entry.storedPath);
        moved.add(entry);
      } catch (error) {
        failures.add(CleanupFailure(entry.originalPath, _describe(error)));
      }
    }

    // Rewritten with what actually happened. A planned row whose file never
    // moved is dropped rather than kept as a promise nothing can honour.
    await _writeManifest([...existing, ...moved]);

    return QuarantineResult(moved: moved, failures: failures);
  }

  /// Puts quarantined files back exactly where they were.
  ///
  /// [ids] names entries; omitting it restores everything. An entry whose
  /// original location is occupied again is reported rather than written over:
  /// this is an undo, and an undo that destroys something to make room is not
  /// one.
  Future<RestoreResult> restore({Iterable<String>? ids}) async {
    final entries = await readManifest();
    if (entries.isEmpty) {
      return const RestoreResult(restored: [], failures: []);
    }

    final wanted = ids?.toSet();
    final restored = <QuarantineEntry>[];
    final failures = <CleanupFailure>[];
    final remaining = <QuarantineEntry>[];

    for (final entry in entries) {
      if (wanted != null && !wanted.contains(entry.id)) {
        remaining.add(entry);
        continue;
      }

      try {
        // Both ends are checked, and the manifest is the reason. It is a JSON
        // file in a folder the user can open, so a hand-edited `originalPath`
        // is an ordinary thing to defend against rather than a paranoid one.
        _requireInsideSandbox(entry.originalPath, 'restore');
        if (!_isInQuarantine(entry.storedPath)) {
          throw CleanupException(
            'That file is not in the quarantine: ${entry.storedPath}',
          );
        }

        final stored = File(entry.storedPath);
        if (!stored.existsSync()) {
          failures.add(
            CleanupFailure(
              entry.originalPath,
              'Nothing left in the quarantine to put back.',
            ),
          );
          continue;
        }
        if (File(entry.originalPath).existsSync()) {
          failures.add(
            CleanupFailure(
              entry.originalPath,
              'Something is at that path again; left in the quarantine.',
            ),
          );
          remaining.add(entry);
          continue;
        }

        await _moveFile(stored, entry.originalPath);
        restored.add(entry);
      } catch (error) {
        failures.add(CleanupFailure(entry.originalPath, _describe(error)));
        remaining.add(entry);
      }
    }

    await _writeManifest(remaining);
    return RestoreResult(restored: restored, failures: failures);
  }

  /// Destroys the quarantine. Returns the bytes reclaimed.
  ///
  /// The separate, explicit act, and the only irreversible one in this file.
  /// Everything before it can be undone from inside the app; this cannot be
  /// undone from anywhere, which is why it is a verb of its own rather than a
  /// step at the end of [quarantine].
  Future<int> empty() async {
    if (!quarantineDir.existsSync()) return 0;

    // True by construction, and asserted anyway: this is the one call in the
    // app that deletes somebody's music for good, and it should be impossible
    // to point it at anything but the app's own folder even after a refactor
    // moves the quarantine somewhere else.
    _requireInsideSandbox(quarantineDir.path, 'empty');

    final freed = await quarantineSizeBytes();
    await quarantineDir.delete(recursive: true);
    return freed;
  }

  /// Bytes the quarantine is occupying.
  Future<int> quarantineSizeBytes() async {
    if (!quarantineDir.existsSync()) return 0;
    var total = 0;
    await for (final entity in quarantineDir.list(recursive: true)) {
      if (entity is! File) continue;
      try {
        total += await entity.length();
      } catch (_) {
        // Vanished mid-walk. Not counting it is the right answer.
      }
    }
    return total;
  }

  /// Everything currently held, oldest first.
  Future<List<QuarantineEntry>> readManifest() async {
    final file = _manifestFile;
    if (!file.existsSync()) return const [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, Object?>) return const [];
      final rows = decoded['entries'];
      if (rows is! List) return const [];
      return [
        for (final row in rows)
          if (row is Map<String, Object?>) QuarantineEntry.fromJson(row),
      ];
    } catch (_) {
      // A manifest that cannot be parsed is not a reason to start deleting
      // things: the files are still there and a person can still find them.
      return const [];
    }
  }

  Future<void> _writeManifest(List<QuarantineEntry> entries) async {
    await quarantineDir.create(recursive: true);
    final temp = File('${_manifestFile.path}.$pid.tmp');
    final body = jsonEncode({
      'version': 1,
      'entries': [for (final entry in entries) entry.toJson()],
    });
    // Written beside and renamed over, so a crash mid-write leaves the previous
    // manifest intact rather than half a JSON document describing files that
    // have already moved.
    await temp.writeAsString(body, flush: true);
    if (_manifestFile.existsSync()) await _manifestFile.delete();
    await temp.rename(_manifestFile.path);
  }

  int _highestId(List<QuarantineEntry> entries) {
    var highest = 0;
    for (final entry in entries) {
      final value = int.tryParse(entry.id);
      if (value != null && value > highest) highest = value;
    }
    return highest;
  }

  Future<void> _moveFile(File from, String to) async {
    await Directory(p.dirname(to)).create(recursive: true);
    try {
      await from.rename(to);
    } on FileSystemException {
      // A sandbox can span a mount point, where rename fails and copy works.
      // The original is released only once the copy is on disk.
      await from.copy(to);
      await from.delete();
    }
  }

  static int _sizeOnDisk(String path) {
    try {
      return File(path).lengthSync();
    } catch (_) {
      return 0;
    }
  }

  static String _safeName(String name) =>
      name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');

  static String _describe(Object error) {
    if (error is CleanupException) return error.message;
    if (error is FileSystemException) {
      return error.osError?.message ?? error.message;
    }
    return error.toString();
  }
}

/// The default probe: does the metadata reader recognise anything in here?
///
/// Headers only — no artwork — so this is a seek and a short read rather than a
/// parse of the audio. It is still the most expensive thing analysis does, and
/// it is the only check that can catch a file which was fine when it was
/// scanned and has rotted since.
bool _headerReadable(File file) {
  try {
    readAllMetadata(file, getImage: false);
    return true;
  } catch (_) {
    return false;
  }
}

// ------------------------------------------------------------ normalisation

/// What two files share when they are the same recording.
///
/// Artist and title, both put through the same laundering, and nothing else.
/// Album is deliberately absent: the same recording appears on the album and on
/// the greatest-hits compilation, and requiring them to match would miss the
/// commonest near-duplicate there is.
class RecordingKey {
  const RecordingKey(this.artist, this.title);

  final String artist;
  final String title;

  /// False when the key is too generic to group on.
  ///
  /// Untagged files all come back as "Unknown Artist", so a key built from one
  /// would happily collect an entire folder of unrelated songs into a single
  /// proposal. Better to leave those alone: a duplicate that was never found
  /// costs disk, and a duplicate that was found wrongly costs music.
  bool get isUsable {
    if (artist.isEmpty || title.length < 2) return false;
    if (_uselessArtists.contains(artist)) return false;
    if (_uselessTitles.contains(title)) return false;
    return true;
  }

  static const _uselessArtists = {
    'unknown artist',
    'unknown',
    'various artists',
    'various',
    'va',
  };

  static const _uselessTitles = {
    'unknown title',
    'unknown',
    'untitled',
    'track',
    'audiotrack',
  };

  @override
  bool operator ==(Object other) =>
      other is RecordingKey && other.artist == artist && other.title == title;

  @override
  int get hashCode => Object.hash(artist, title);

  @override
  String toString() => '$artist — $title';
}

/// The key [track] would be matched on.
RecordingKey recordingKeyFor(Track track) =>
    RecordingKey(normaliseArtist(track.artist), normaliseTitle(track.title));

/// Laundering common to both fields.
String _normalise(String value, {required bool isTitle}) {
  var working = _fold(value);

  // Featured credits and bracketed noise interleave — "Song (Remastered) [feat.
  // X]" is a real thing a tagger will produce — so both are stripped until
  // neither has anything left to take.
  var previous = '';
  while (previous != working) {
    previous = working;
    working = working.replaceFirst(_featuredSuffix, '');
    working = _stripNoiseTail(working);
  }

  if (isTitle) working = working.replaceFirst(_trackNumberPrefix, '');

  return _stripArticle(_squash(working));
}

/// Normalises a performer's name. "The Beatles" and "Beatles" are the same band.
String normaliseArtist(String artist) => _normalise(artist, isTitle: false);

/// Normalises a song title.
String normaliseTitle(String title) => _normalise(title, isTitle: true);

/// Lowercase, with accents and typographic punctuation flattened.
///
/// One file ripped on a Mac and one bought from a store will disagree about
/// the apostrophe in "Don't" and about whether Beyoncé has an accent, and both
/// disagreements are about the tagger rather than about the song.
String _fold(String value) {
  final buffer = StringBuffer();
  for (final rune in value.toLowerCase().runes) {
    final character = String.fromCharCode(rune);
    buffer.write(_foldings[character] ?? character);
  }
  return buffer.toString();
}

const _foldings = <String, String>{
  'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a', 'ā': 'a',
  'ç': 'c', 'ć': 'c', 'č': 'c',
  'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ę': 'e', 'ě': 'e',
  'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i',
  'ñ': 'n', 'ń': 'n', 'ň': 'n',
  'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ø': 'o', 'ō': 'o',
  'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ů': 'u',
  'ý': 'y', 'ÿ': 'y',
  'ž': 'z', 'ź': 'z', 'ż': 'z',
  'š': 's', 'ś': 's',
  'ł': 'l', 'đ': 'd', 'ß': 'ss', 'æ': 'ae', 'œ': 'oe', 'þ': 'th',
  // Typographic punctuation, flattened to the ASCII a keyboard produces.
  '\u2018': "'", '\u2019': "'", '\u201a': "'", '\u201b': "'",
  '\u201c': '"', '\u201d': '"', '\u201e': '"',
  '\u2010': '-', '\u2011': '-', '\u2012': '-', '\u2013': '-', '\u2014': '-',
  '\u2015': '-', '\u2026': '...', '\u00b7': ' ', '\u00a0': ' ',
};

/// Credits that name a guest. Anything from here to the end of the field goes.
///
/// Bare "with" is left alone on purpose. It appears inside band names — Sleeping
/// With Sirens — and inside titles, and cutting a title in half at the wrong
/// "with" is exactly the kind of mistake that proposes destroying the wrong
/// song.
final _featuredSuffix = RegExp(
  r"\s+(?:feat\.?|ft\.?|featuring|w/)\s+.*$",
  caseSensitive: false,
);

/// A trailing bracket group of any of the three shapes.
final _trailingBracket = RegExp(r'\s*[(\[{]([^()\[\]{}]*)[)\]}]\s*$');

/// Track numbers as taggers actually write them.
///
/// Every alternative demands a separator or a leading zero, and that is the
/// whole design. A bare `\d+\s` would eat the opening of "99 Problems", "7
/// Nation Army" and "24 Hours", turning three unrelated songs into candidates
/// for deletion. `01 ` cannot be a lyric; `99 ` routinely is.
final _trackNumberPrefix = RegExp(
  r'^\s*(?:\d{1,3}\s*[._)\]]\s*|\d{1,3}\s+-\s+|0\d\s+)',
);

final _leadingArticle = RegExp(r'^(?:the|a|an)\s+');

final _apostrophes = RegExp(r"['`\u00b4]");
final _notWord = RegExp(r'[^a-z0-9 ]');
final _runsOfSpace = RegExp(r'\s+');

/// Bracketed tails that describe the *packaging* rather than the recording.
///
/// The list is short on purpose, and what it leaves out matters more than what
/// it contains. `(Live)`, `(Acoustic)`, `(Demo)`, `(Remix)`, `(Radio Edit)` and
/// `(Single Version)` all stay, because each of them names a genuinely
/// different performance or edit — stripping them would group the live take
/// with the studio take and then offer to delete one of them.
const _noiseTails = <String>{
  'remaster',
  'remastered',
  'remaster version',
  'remastered version',
  'digital remaster',
  'digitally remastered',
  'hd remaster',
  'explicit',
  'explicit version',
  'explicit content',
  'clean',
  'clean version',
  'deluxe',
  'deluxe edition',
  'deluxe version',
  'bonus',
  'bonus track',
  'bonus tracks',
  'album version',
  'original album version',
  'mono',
  'stereo',
  'mono version',
  'stereo version',
};

final _datedRemaster = <RegExp>[
  RegExp(r'^(?:19|20)\d{2}\s+(?:digital\s+)?remaster(?:ed)?(?: version)?$'),
  RegExp(r'^remaster(?:ed)?(?: in)?\s+(?:19|20)\d{2}$'),
];

final _featuredLead = RegExp(r'^(?:feat|ft|featuring|w)\s');

/// Removes one trailing bracket group when — and only when — it is noise.
///
/// Only from the end, and only one at a time, so "Song (Remastered) Part 2"
/// keeps its middle. An unrecognised tail is left in place and goes on to be
/// part of the comparison, which is the conservative direction: a tail this
/// does not understand prevents a match rather than allowing a wrong one.
String _stripNoiseTail(String value) {
  final match = _trailingBracket.firstMatch(value);
  if (match == null) return value;
  final content = _squash(match.group(1) ?? '');
  if (content.isEmpty ||
      _featuredLead.hasMatch(content) ||
      _noiseTails.contains(content) ||
      _datedRemaster.any((pattern) => pattern.hasMatch(content))) {
    return value.substring(0, match.start).trim();
  }
  return value;
}

/// Down to letters, digits and single spaces.
///
/// Apostrophes are deleted where other punctuation becomes a space, so "Don't"
/// and "Dont" agree while "Jay-Z" and "Jay Z" also do.
String _squash(String value) => value
    .replaceAll(_apostrophes, '')
    .replaceAll('&', ' and ')
    .replaceAll(_notWord, ' ')
    .replaceAll(_runsOfSpace, ' ')
    .trim();

/// Drops one leading article.
///
/// It costs something: "The End" and "End" become the same string, and they are
/// not the same song. The duration window and the artist have to carry that,
/// and they do — two different songs by one artist, both within two seconds of
/// each other, one of them the other's title minus "The", is a coincidence
/// nobody's library has actually contained.
String _stripArticle(String value) {
  final stripped = value.replaceFirst(_leadingArticle, '');
  return stripped.isEmpty ? value : stripped;
}
