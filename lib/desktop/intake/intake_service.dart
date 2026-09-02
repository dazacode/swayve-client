import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/models/intake.dart';
import '../../core/models/track.dart';
import '../../core/utils/file_hash.dart';
import '../scanner/metadata_extractor.dart';
import 'music_place.dart';
import 'vault_layout.dart';

/// Something went wrong that the caller has to be told about rather than
/// recover from — an intake already running, a batch that cannot be undone.
/// Failures of individual files are not this: those are recorded in the
/// journal and reported at the end, because one locked file is not a reason to
/// abandon four thousand others.
class IntakeException implements Exception {
  const IntakeException(this.message);
  final String message;

  @override
  String toString() => 'IntakeException: $message';
}

/// What one ticked place would contribute, measured rather than remembered.
class IntakePlacePlan {
  const IntakePlacePlan({
    required this.place,
    required this.files,
    required this.bytes,
    required this.knownFiles,
    required this.knownBytes,
    required this.sameVolume,
    required this.insideSandbox,
  });

  final MusicPlace place;

  /// Files that would actually be brought in, and their size. Already has the
  /// skipped ones taken out.
  final int files;
  final int bytes;

  /// Files passed over because a previous intake already dealt with them.
  final int knownFiles;
  final int knownBytes;

  /// Whether this place sits on the same drive as the sandbox.
  ///
  /// The single most consequential fact on the consent screen. Same drive, and
  /// a move is a rename: instant, and it needs no free space at all whatever
  /// the library weighs. Different drive, and a move costs exactly what a copy
  /// costs, because the bytes have to travel either way.
  final bool sameVolume;

  /// True when the place is already under the sandbox, so there is nothing to
  /// bring in. Reported rather than dropped, because a place vanishing from
  /// the list without explanation reads as a bug.
  final bool insideSandbox;
}

/// The honest answer to "what happens if I say yes".
class IntakePlan {
  const IntakePlan({
    required this.sandboxPath,
    required this.places,
    required this.files,
    required this.bytes,
    required this.knownFiles,
    required this.knownBytes,
    required this.room,
  });

  final String sandboxPath;
  final List<IntakePlacePlan> places;

  /// Files that would be brought in, and what they weigh.
  final int files;
  final int bytes;

  /// Files already taken in by an earlier run, which will be passed over.
  final int knownFiles;
  final int knownBytes;

  /// What could be established about the sandbox's drive.
  final SandboxRoom room;

  /// Free space on the sandbox's drive, or null when the machine would not
  /// say. Null is shown as unknown rather than as plenty — claiming there is
  /// room and then filling somebody's system drive is the one outcome worth
  /// being careful about here.
  int? get freeBytes => room.freeBytes;

  /// Whether anything can be written to the sandbox at all. False is a
  /// different sentence from an unknown amount of space, and the consent
  /// screen has to say the right one: "there may not be room" is advice, and
  /// "this folder cannot be written to" is a blocked button.
  bool get sandboxWritable => room.writable;

  /// True when every chosen place is on the sandbox's drive, which is what
  /// makes a move free.
  bool get everyPlaceOnSandboxVolume => places
      .where((place) => !place.insideSandbox)
      .every((place) => place.sameVolume);

  /// What a copy would consume. A copy always writes every byte again.
  int get copyCostBytes => bytes;

  /// What a move would consume. Only the files coming from another drive have
  /// to be written; the rest are renames.
  int get moveCostBytes => places
      .where((place) => !place.sameVolume && !place.insideSandbox)
      .fold(0, (total, place) => total + place.bytes);

  bool get copyFits => room.roomFor(copyCostBytes);
  bool get moveFits => room.roomFor(moveCostBytes);

  bool get isEmpty => files == 0;
}

/// What could be found out about the sandbox before anything was promised.
///
/// Two separate questions, kept separate. Whether the folder can be written to
/// is answered by writing to it, costs nothing, and is never in doubt. How
/// much room is left is answered by a diagnostic tool that some Windows
/// editions do not ship and some policies forbid — so it can genuinely be
/// unknown, and unknown has to be sayable without it collapsing into "no
/// room". A copy recommendation that quietly turns into a move because a
/// command-line tool was missing is the failure this shape exists to prevent.
class SandboxRoom {
  const SandboxRoom({required this.writable, required this.freeBytes});

  /// Nothing can be written here — the folder is read-only, on a disconnected
  /// drive, or the account has no permission. A refusal, not a warning.
  final bool writable;

  /// Bytes free, or null when it could not be established.
  final int? freeBytes;

  /// True when there is a real number to show, rather than a shrug.
  bool get isMeasured => freeBytes != null;

  /// Whether [bytes] can be promised. An unmeasured drive is allowed to be
  /// tried — refusing every intake on a machine without `fsutil` would be
  /// worse than letting a transfer run and report the failure it hits — but a
  /// drive that cannot be written to is not.
  bool roomFor(int bytes) =>
      writable && (freeBytes == null || bytes < freeBytes!);
}

/// One file, and what became of it, the moment it happened.
///
/// The journal already records all of this and is the authority on it. This is
/// the same information while it is still news: a transfer that has been
/// running for four minutes needs to be able to show that it is working, and
/// "working" is a list of things that have just happened rather than a number
/// that has not moved since the current file started.
class IntakeEvent {
  const IntakeEvent({
    required this.at,
    required this.outcome,
    required this.sourcePath,
    this.destPath,
    this.detail,
  });

  final DateTime at;
  final IntakeOutcome outcome;
  final String sourcePath;
  final String? destPath;

  /// The OS error for a failure, or the path of the copy already held for a
  /// duplicate.
  final String? detail;
}

/// Live state of a run, for the window to draw.
class IntakeProgress {
  const IntakeProgress({
    required this.batch,
    required this.mode,
    required this.startedAt,
    required this.totalFiles,
    required this.totalBytes,
    required this.doneFiles,
    required this.doneBytes,
    required this.duplicateFiles,
    required this.failedFiles,
    required this.skippedFiles,
    this.phase = IntakePhase.transferring,
    this.foundFiles = 0,
    this.currentPath,
    this.currentBytes = 0,
    this.currentTotalBytes = 0,
    this.log = const [],
    this.problems = const [],
    this.problemsDropped = 0,
  });

  /// Which part of the run this is.
  ///
  /// Published from the instant [IntakeService.start] is called rather than
  /// from the first byte, because the gap between those two is exactly where
  /// somebody decides the app has hung.
  final IntakePhase phase;

  /// Files counted so far during [IntakePhase.preparing].
  ///
  /// The only honest number that phase has. There is no total to be a fraction
  /// of, because establishing the total is the work — so the screen shows this
  /// climbing instead of a bar that would have to lie about where it is.
  final int foundFiles;

  /// How far into the file named by [currentPath], and how big that file is.
  ///
  /// Separate from [doneBytes] so the screen can show the one thing a stalled
  /// bar cannot: that a single 60 MB track is 40 MB of the way through rather
  /// than stuck. [doneBytes] already includes [currentBytes]; these two are
  /// here so the file in hand can have a line of its own.
  final int currentBytes;
  final int currentTotalBytes;

  /// When the run began, so a rate and a time remaining can be worked out.
  ///
  /// Held rather than an elapsed duration because this object is rebuilt at
  /// ten a second and a duration would be stale the instant it was made.
  final DateTime startedAt;

  /// The last few hundred files to settle, newest first. Bounded: a forty
  /// thousand file run would otherwise accumulate a list nobody reads and the
  /// journal already holds in full.
  final List<IntakeEvent> log;

  /// Failures, kept apart from [log] because they are rare, important, and
  /// must not scroll out of a debug feed before anybody has seen them.
  final List<IntakeEvent> problems;

  /// Failures beyond what [problems] can hold. Stated rather than silently
  /// dropped — a list that says "and 40 more" is honest, and a list that just
  /// stops is not.
  final int problemsDropped;

  final String batch;
  final IntakeMode mode;

  final int totalFiles;
  final int totalBytes;

  /// Files that landed in the sandbox. Duplicates and failures are counted
  /// separately, because "3,102 of 3,400" with no explanation of the other 298
  /// is the kind of progress bar this app is trying not to be.
  final int doneFiles;

  /// Bytes accounted for, whatever became of them.
  final int doneBytes;

  final int duplicateFiles;
  final int failedFiles;
  final int skippedFiles;

  final String? currentPath;

  int get settledFiles =>
      doneFiles + duplicateFiles + failedFiles + skippedFiles;

  /// Measured in bytes, never in files.
  ///
  /// A library is 3 MB MP3s next to 60 MB FLACs, so a file counter spends the
  /// first half of a run racing and the second half apparently stuck. Bytes
  /// move at the speed of the disk, which is what the bar is actually about.
  double? get fraction =>
      totalBytes == 0 ? null : (doneBytes / totalBytes).clamp(0.0, 1.0);

  /// Bytes a second, averaged over the whole run so far, or null before there
  /// is enough of a run to divide by.
  ///
  /// Averaged rather than sampled on purpose. An instantaneous rate on a
  /// transfer that alternates 3 MB files with 60 MB ones swings by an order of
  /// magnitude between frames, and a number that flickers is read as a fault
  /// rather than as precision.
  double? rateBytesPerSecond(DateTime now) {
    final seconds = now.difference(startedAt).inMilliseconds / 1000;
    if (seconds < 1 || doneBytes <= 0) return null;
    return doneBytes / seconds;
  }

  /// Roughly how much longer, or null when it cannot honestly be said.
  ///
  /// Null while a same-volume run is under way, and that is the interesting
  /// case rather than a gap: those files are renamed, not copied, so they
  /// complete at a rate that has nothing to do with disk throughput and an
  /// estimate drawn from it would be nonsense. It is also null early on, when
  /// the only thing an estimate could be based on is one file.
  Duration? remaining(DateTime now) {
    final rate = rateBytesPerSecond(now);
    if (rate == null || rate <= 0) return null;
    final left = totalBytes - doneBytes;
    if (left <= 0) return Duration.zero;
    final seconds = left / rate;
    if (seconds > const Duration(days: 1).inSeconds) return null;
    return Duration(seconds: seconds.round());
  }
}

/// Brings music into the folder the app owns.
///
/// This is the only thing in the app that touches files somebody else put
/// somewhere on purpose, and every decision here is shaped by that. The order
/// of operations is not an implementation detail: the plan is written to the
/// journal before a byte moves, a file's bytes are verified where they landed
/// before the original is released, and a duplicate leaves the original alone
/// rather than tidying it away. Any of those reversed would turn a mistake
/// into somebody's music being gone.
class IntakeService extends ChangeNotifier {
  IntakeService({required AppDatabase db}) : _db = db;

  final AppDatabase _db;

  /// Forces the copy-and-verify path even where a rename would do.
  ///
  /// Exists because the interesting half of this class only runs when the
  /// source and the sandbox are on different drives, and a test machine has no
  /// guaranteed second drive to put a temp folder on.
  @visibleForTesting
  bool alwaysTransferBytes = false;

  /// Called with the freshly written copy, after the bytes are down and before
  /// they are checked. The seam a test needs to damage a copy the way a failing
  /// disk would, and see that the original survives it.
  @visibleForTesting
  void Function(File landed)? afterCopy;

  /// Makes every rename of a whole file refuse, so the copy-and-delete
  /// fallback behind it can be exercised. See [_renameOnto].
  @visibleForTesting
  bool refuseRenames = false;

  /// How many times this service has read a file from one end to the other.
  ///
  /// The number that decides how long an intake takes, exposed so a test can
  /// hold it to account. Every pass over a whole file goes through [_hash] or
  /// through [_copyBytes], and both count here — so "a copy reads each file
  /// once" and "a same-drive move reads nothing" stop being claims in a comment
  /// and become assertions that fail when somebody reintroduces a pass.
  ///
  /// Reset by each run, not cumulative across the service's life.
  @visibleForTesting
  int wholeFileReads = 0;

  bool _running = false;
  bool _cancelled = false;
  bool _disposed = false;

  IntakePhase _phase = IntakePhase.preparing;

  /// Files seen so far by the walk, before there is a total to divide by.
  int _foundFiles = 0;

  String? _batch;
  IntakeMode _mode = IntakeMode.copy;
  int _totalFiles = 0;
  int _totalBytes = 0;
  int _doneFiles = 0;
  int _duplicateFiles = 0;
  int _failedFiles = 0;
  int _skippedFiles = 0;

  /// Bytes belonging to files that have settled, and bytes of the file being
  /// transferred right now. Kept apart so a 60 MB copy in progress moves the
  /// bar rather than sitting still until it finishes.
  int _settledBytes = 0;
  int _currentBytes = 0;

  String? _currentPath;
  int _currentTotalBytes = 0;
  DateTime _startedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// What has just happened, newest first, bounded.
  ///
  /// A window on a long transfer needs to prove it is alive, and the honest
  /// proof is a list of files that have just been dealt with. Bounded because
  /// this is a feed and not a record — the journal is the record, holds every
  /// row, and is what the finished screen reads.
  final List<IntakeEvent> _log = [];
  final List<IntakeEvent> _problems = [];
  int _problemsDropped = 0;

  static const _logLimit = 200;
  static const _problemLimit = 200;

  Timer? _ticker;
  bool _pendingNotification = false;
  int _tempCounter = 0;

  bool get isRunning => _running;

  /// The last run's state, kept after it finishes so the summary can be shown
  /// on the screen the run happened on.
  ///
  /// Non-null from the moment [start] is called, which is the change that made
  /// the progress screen honest. It used to appear only once a batch existed —
  /// after the walk had counted every file and the plan had been written down —
  /// so the first and least explicable stretch of a long intake was the one
  /// stretch with nothing to show. A run with no batch yet reports
  /// [IntakePhase.preparing] and an empty id, and every screen that draws it
  /// keys off the phase rather than off the id.
  IntakeProgress? get progress {
    final batch = _batch;
    if (batch == null && !_running) return null;
    return IntakeProgress(
      batch: batch ?? '',
      phase: _phase,
      foundFiles: _foundFiles,
      mode: _mode,
      startedAt: _startedAt,
      totalFiles: _totalFiles,
      totalBytes: _totalBytes,
      doneFiles: _doneFiles,
      doneBytes: _settledBytes + _currentBytes,
      duplicateFiles: _duplicateFiles,
      failedFiles: _failedFiles,
      skippedFiles: _skippedFiles,
      currentPath: _currentPath,
      currentBytes: _currentBytes,
      currentTotalBytes: _currentTotalBytes,
      // Copied rather than handed out. These lists are mutated on every file,
      // and a widget holding the live one would be rebuilt from underneath
      // itself mid-frame.
      log: List.unmodifiable(_log),
      problems: List.unmodifiable(_problems),
      problemsDropped: _problemsDropped,
    );
  }

  // ------------------------------------------------------------------- plan

  /// Measures what the chosen places would actually cost.
  ///
  /// Re-enumerates rather than trusting the counts the sweep produced. Those
  /// were gathered to fill a list quickly, possibly minutes ago, and this
  /// number is about to appear next to a button that moves somebody's music.
  ///
  /// Creates the sandbox folder if it is not there yet, because proving that
  /// somewhere can be written to means writing to it. Nothing else about the
  /// user's files is touched, and no consent is spent by an empty folder
  /// existing at a path they have already nominated.
  Future<IntakePlan> plan(
    List<MusicPlace> places, {
    required String sandboxPath,
  }) async {
    final hauls = await _gather(places, sandboxPath: sandboxPath);

    return IntakePlan(
      sandboxPath: sandboxPath,
      places: [
        for (final haul in hauls)
          IntakePlacePlan(
            place: haul.place,
            files: haul.files.length,
            bytes: haul.files.fold(0, (total, file) => total + file.size),
            knownFiles: haul.knownFiles,
            knownBytes: haul.knownBytes,
            sameVolume: _sameVolume(haul.place.path, sandboxPath),
            insideSandbox: _isInside(haul.place.path, sandboxPath),
          ),
      ],
      files: hauls.fold(0, (total, haul) => total + haul.files.length),
      bytes: hauls.fold(
        0,
        (total, haul) =>
            total + haul.files.fold(0, (sum, file) => sum + file.size),
      ),
      knownFiles: hauls.fold(0, (total, haul) => total + haul.knownFiles),
      knownBytes: hauls.fold(0, (total, haul) => total + haul.knownBytes),
      room: await measureSandboxRoom(sandboxPath),
    );
  }

  // -------------------------------------------------------------- the run

  /// Brings [places] into the sandbox, and returns the finished batch.
  ///
  /// Null when there was nothing left to bring — every file already known, or
  /// the places turned out to be empty. That is a real outcome and not a
  /// failure, and it deliberately does not open a batch: an empty row in the
  /// history is a record of nothing.
  Future<IntakeBatch?> start({
    required List<MusicPlace> places,
    required IntakeMode mode,
    required String sandboxPath,
  }) async {
    if (_running) {
      throw const IntakeException('An intake is already running.');
    }

    // Running from here rather than from the first byte. The walk below can
    // take the better part of a minute on a drive full of music, and for as
    // long as this said false the screen had no way to tell "counting your
    // files" from "nothing is happening".
    _beginReporting(mode);

    final List<_Haul> hauls;
    try {
      // Enumerated again rather than carried over from [plan]. The walk is
      // cheap beside the transfer that follows, and a file list from a screen
      // the user has been reading for a minute is a file list that may no
      // longer be true.
      hauls = await _gather(places, sandboxPath: sandboxPath);
    } catch (error) {
      _endReporting();
      rethrow;
    }

    // The count, once it is final and while the phase it belongs to is still
    // the one on screen. Everything during the walk goes through the ticker,
    // which coalesces to ten a second — right for a number climbing past four
    // thousand, and wrong for the last value, which would otherwise be
    // overwritten by the phase change before it was ever published.
    _currentPath = null;
    _notify(immediate: true);

    final files = [for (final haul in hauls) ...haul.files];
    if (files.isEmpty) {
      _endReporting();
      return null;
    }

    final batch = const Uuid().v4();
    final roots = [for (final haul in hauls) haul.place.path];

    // Everything, written down, before anything is touched. A crash from here
    // on can only ever leave work that is not recorded as finished — never
    // work finished with no record that it happened.
    _db.beginIntake(batch: batch, mode: mode, roots: roots, files: files);

    return _run(
      batch: batch,
      mode: mode,
      rows: _db.pendingIntakeFiles(batch),
      sandboxPath: sandboxPath,
      roots: roots,
    );
  }

  /// Puts the service into a state a screen can draw, before there is a batch.
  ///
  /// Clears last run's tallies as well as setting the flags: this is the point
  /// where the previous run's summary stops being the truth, and leaving its
  /// numbers up while a new walk counts would show somebody the wrong library's
  /// figures under the word "Setting up".
  void _beginReporting(IntakeMode mode) {
    _running = true;
    _cancelled = false;
    _phase = IntakePhase.preparing;
    _foundFiles = 0;
    wholeFileReads = 0;
    _batch = null;
    _mode = mode;
    _totalFiles = 0;
    _totalBytes = 0;
    _doneFiles = 0;
    _duplicateFiles = 0;
    _failedFiles = 0;
    _skippedFiles = 0;
    _settledBytes = 0;
    _currentBytes = 0;
    _currentTotalBytes = 0;
    _currentPath = null;
    _startedAt = DateTime.now();
    _log.clear();
    _problems.clear();
    _problemsDropped = 0;
    _notify(immediate: true);
    _startTicker();
  }

  /// Backs out of [_beginReporting] when the run never reached a batch — the
  /// places were empty, or the walk itself failed.
  void _endReporting() {
    _stopTicker();
    _running = false;
    _currentPath = null;
    _notify(immediate: true);
  }

  /// Stops after the file in flight, or part way through it.
  ///
  /// Checked between files and between chunks of a copy, so pressing this
  /// during a 60 MB transfer stops within a megabyte rather than at the end of
  /// the file. Everything not attempted is settled as skipped, so the journal
  /// never keeps a row that claims to still be pending on a run that has ended.
  void cancel() {
    if (!_running) return;
    _cancelled = true;
    _notify(immediate: true);
  }

  /// Picks up a run that died — the app was closed, or the machine was.
  ///
  /// Reads only what is still pending, so a file that settled before the crash
  /// is never touched a second time.
  Future<void> resume(String batchId, {required String sandboxPath}) async {
    if (_running) {
      throw const IntakeException('An intake is already running.');
    }

    final batch = _db.intakeBatch(batchId);
    if (batch == null) {
      throw IntakeException('There is no intake with the id $batchId.');
    }
    if (!batch.isRunning) return;

    final rows = _db.pendingIntakeFiles(batchId);
    if (rows.isEmpty) {
      // Every file settled and only the closing update was lost.
      _db.finishIntake(batchId, IntakeState.done);
      return;
    }

    _beginReporting(batch.mode);
    await _run(
      batch: batchId,
      mode: batch.mode,
      rows: rows,
      sandboxPath: sandboxPath,
      roots: batch.roots,
    );
  }

  Future<IntakeBatch?> _run({
    required String batch,
    required IntakeMode mode,
    required List<IntakeRecord> rows,
    required String sandboxPath,
    required List<String> roots,
  }) async {
    // [start] and [resume] have both already called [_beginReporting], so the
    // flags and the tallies are clear. What is new here is a batch to name and
    // a denominator to count against.
    _running = true;
    _batch = batch;
    _mode = mode;
    _totalFiles = rows.length;
    _totalBytes = rows.fold(0, (total, row) => total + row.size);
    _phase = IntakePhase.checking;
    _notify(immediate: true);

    try {
      final sandbox = Directory(sandboxPath);
      await sandbox.create(recursive: true);
      final held = await _indexSandbox(sandbox);

      _phase = IntakePhase.transferring;
      // The clock starts where the bytes do. Everything before this point —
      // walking the places, sweeping the sandbox — moves no bytes at all, and
      // folding that time into the average would make the first minute's
      // "time remaining" a number drawn from a period when the rate was zero.
      //
      // A resumed run starts its clock here too rather than at the original
      // batch's start, for the stronger version of the same reason: it is
      // saying how much longer *this sitting* will take, and folding in the
      // hours the app was closed would put the estimate somewhere next week.
      _startedAt = DateTime.now();
      _notify(immediate: true);

      // Destinations that rows in this batch have already settled on. Empty on
      // a fresh run, and on a resumed one it is what stops a stale claim from
      // deleting a file that a later row finished writing to the same path.
      final spokenFor = <String>{
        for (final settled in _db.intakeFiles(batch))
          if (settled.outcome.isSettled && settled.destPath != null)
            _key(settled.destPath!),
      };

      for (final row in rows) {
        if (_cancelled) {
          _settle(
            row,
            IntakeOutcome.skipped,
            detail: 'The run was stopped before this file was reached.',
          );
          continue;
        }

        _currentPath = row.sourcePath;
        _currentBytes = 0;
        _currentTotalBytes = row.size;
        _notify();

        try {
          await _bring(
            row,
            sandbox: sandbox,
            held: held,
            roots: roots,
            spokenFor: spokenFor,
          );
        } catch (error) {
          // One file's problem is one file's problem. The loop carries on, and
          // the reason goes in the row where the user can read it afterwards.
          _settle(row, IntakeOutcome.failed, detail: _describe(error));
        }
      }
    } catch (error) {
      // The run itself came apart — the sandbox could not be created, or the
      // drive it is on went away. Every row left pending is settled with the
      // reason before the batch closes, so no row is left claiming to be
      // waiting for a run that has ended and will not be resumed.
      for (final row in _db.pendingIntakeFiles(batch)) {
        _settle(row, IntakeOutcome.failed, detail: _describe(error));
      }
      rethrow;
    } finally {
      _stopTicker();
      _currentPath = null;
      _currentBytes = 0;
      _currentTotalBytes = 0;
      _running = false;
      // The bytes have stopped moving but the work has not finished: whoever
      // called this now reads the sandbox back to turn the files into songs.
      // Left on [IntakePhase.transferring] the screen would show a finished
      // transfer and no reason for the minutes that follow it.
      _phase = IntakePhase.indexing;
      _db.finishIntake(
        batch,
        _cancelled ? IntakeState.cancelled : IntakeState.done,
      );
      _notify(immediate: true);
    }

    return _db.intakeBatch(batch);
  }

  /// One file, from wherever it was to where it belongs.
  ///
  /// ## How many times this reads the file
  ///
  /// The number that decides how long an intake takes, so it is worth stating.
  /// This used to read every file three times over — once to hash it, once to
  /// copy it, and once to verify what landed — which on a library of any size
  /// is most of the wait, and nearly all of it is SHA-256 rather than the disk.
  /// Now:
  ///
  /// * **A same-drive move reads nothing.** It never did move bytes, but it did
  ///   hash them, so the "instant" the consent screen promises was a full read
  ///   of the library. See [_SandboxIndex]: a file whose size matches nothing
  ///   in the sandbox cannot be a duplicate of anything in it, so there is no
  ///   question left to answer and the rename happens immediately.
  /// * **A copy reads once.** The hash is computed from the bytes as they go
  ///   past rather than from a pass of its own.
  /// * **A move that has to transfer bytes reads twice** — once on the way
  ///   through, once back off the disk to check what arrived.
  ///
  /// That last asymmetry is the only judgement call here, and it is the
  /// original rule read literally rather than a relaxation of it. The read-back
  /// exists so that a copy which silently truncated or landed on a bad sector
  /// can never be the reason *the only remaining copy is deleted*. A move
  /// deletes the original, so it reads back. A copy does not delete anything —
  /// every original is still sitting where it always was — so it checks the
  /// landed length, which is what catches a truncation or a full disk, and
  /// leaves the rest to the scan that reads the library afterwards.
  Future<void> _bring(
    IntakeRecord row, {
    required Directory sandbox,
    required _SandboxIndex held,
    required List<String> roots,
    required Set<String> spokenFor,
  }) async {
    // A pending row carrying a destination is a claim left by a run that died
    // between staking one and settling it. It is the only evidence that
    // survives the file leaving its source, so it is read before anything
    // else. A fresh run never gets here with one: `beginIntake` writes rows
    // with no destination at all.
    final claimed = row.destPath;
    if (claimed != null &&
        await _reconcileClaim(row, claimed, spokenFor: spokenFor, held: held)) {
      return;
    }

    final source = File(row.sourcePath);
    if (!source.existsSync()) {
      _settle(
        row,
        IntakeOutcome.failed,
        detail: switch ((claimed != null, row.mode)) {
          // Claimed, and nothing matching arrived. The bytes did not reach the
          // sandbox and are not at their source either — a provable loss,
          // recorded as one, rather than the guess this used to have to be.
          (true, _) =>
            'The transfer did not finish, and the file is no '
                'longer where it was.',
          // No claim to check against, because the row predates one. The file
          // was almost certainly renamed into the sandbox in the instant
          // between the rename and the row being updated, but the hash that
          // would find it could only have come from the file that is gone. So
          // nothing is touched and the row says exactly that.
          (false, IntakeMode.move) =>
            'The file was no longer here. An interrupted run may already have '
                'brought it in.',
          (false, IntakeMode.copy) => 'The file was no longer here.',
        },
      );
      return;
    }

    // The hash, but only if it can possibly matter yet.
    //
    // Identical bytes are identical in length, so a file whose size matches
    // nothing the sandbox holds cannot be a duplicate of anything in it — and
    // the only reason to hash a file *before* moving it was to ask that
    // question. On a first intake, where the sandbox is empty, this is every
    // file, and the whole of the old pre-hashing pass disappears.
    //
    // Null here does not mean "no hash". It means "not known yet": the copy
    // path below computes it from the bytes as they pass, and the rename path
    // leaves it to the scan that reads the library afterwards.
    var hash = held.couldHold(row.size) ? await _hash(source) : null;

    if (hash != null) {
      final existing = await held.holderOf(hash, row.size);
      if (existing != null) {
        // The sandbox already holds these exact bytes. The original stays where
        // it is, untouched, whichever mode is running — deleting somebody's
        // file because we happen to have a copy of it is not something they
        // agreed to when they said move, and cleanup is a separate conversation
        // held inside the sandbox where it is safe.
        _settle(row, IntakeOutcome.duplicate, hash: hash, detail: existing);
        return;
      }
    }

    final tags = extractMetadata(
      source,
      libraryRoot: _rootFor(row.sourcePath, roots),
      // Artwork is decoded, allocated and thrown away here; the scanner writes
      // the covers when it indexes the sandbox afterwards. On a few thousand
      // files that is minutes of work for nothing.
      readArtwork: false,
    );

    final wanted = vaultPath(
      sandboxPath: sandbox.path,
      // The album artist, where there is one: it is what keeps a compilation
      // in one folder instead of scattering it across twelve guest artists.
      artist: tags.albumArtist.trim().isEmpty ? tags.artist : tags.albumArtist,
      album: tags.album,
      title: tags.title,
      trackNumber: tags.trackNumber,
      discNumber: tags.discNumber,
      extension: p.extension(row.sourcePath),
    );

    final destination = await _freeDestination(wanted, row.size, hash, source);
    if (destination.duplicateOf != null) {
      // Resolving the destination is the one thing that can force the hash to
      // be worked out after all — an occupant of exactly the right length has
      // to be compared properly — so take whichever of the two is known.
      final known = destination.hash ?? hash;
      _settle(
        row,
        IntakeOutcome.duplicate,
        hash: known,
        detail: destination.duplicateOf,
      );
      if (known != null) {
        held.remember(destination.duplicateOf!, row.size, known);
      }
      return;
    }
    hash ??= destination.hash;

    final dest = destination.path;
    await Directory(p.dirname(dest)).create(recursive: true);

    // Where this file is going, written down while the row is still pending and
    // before anything on disk moves. This is what makes a run that dies from
    // here on recoverable rather than merely recorded: the next launch has a
    // path to look at, which is the difference between knowing and supposing.
    //
    // The hash goes in when it is known. It is not always known yet, and the
    // claim is deliberately not made to wait for it — waiting would mean
    // reading the whole file first, which is the pass this change exists to
    // remove. [_reconcileClaim] knows how to make good on a claim either way.
    _db.claimIntakeFile(row.id, destPath: dest, hash: hash);

    final byRename =
        row.mode == IntakeMode.move &&
        !alwaysTransferBytes &&
        _sameVolume(row.sourcePath, sandbox.path);

    if (byRename) {
      try {
        await _renameOnto(source, dest);
        _settle(row, IntakeOutcome.done, destPath: dest, hash: hash);
        if (hash != null) held.remember(dest, row.size, hash);
        return;
      } on FileSystemException {
        // A drive letter is not a volume. A junction, a mounted folder or a
        // subst'd path all share a root and are still a different filesystem
        // underneath, and the rename is where that is discovered. Falling
        // through costs a full copy of one file and nothing else.
      }
    }

    // Written under a name nothing will mistake for music, and moved into
    // place only once it is complete and checked. A `.part` left by a crash is
    // ignored by the scanner and swept up by the next run.
    final temp = _partFile(p.dirname(dest));

    try {
      // The bytes are hashed as they go past, so the copy is also the read that
      // learns what this file is. That is the whole of the saving: the old pass
      // that read the file end to end purely to name it is gone.
      final sent = await _copyBytes(source, temp);

      if (_cancelled) {
        await _deleteQuietly(temp);
        _settle(
          row,
          IntakeOutcome.skipped,
          detail: 'The run was stopped part way through this file.',
        );
        return;
      }

      if (hash != null && sent != hash) {
        // The file changed between being hashed and being read. Rare, and worth
        // refusing rather than papering over: something else is writing to it,
        // and whichever of the two hashes we recorded would be a claim about
        // bytes that no longer exist.
        await _deleteQuietly(temp);
        _settle(
          row,
          IntakeOutcome.failed,
          detail:
              'The file changed while it was being read, so nothing was '
              'moved.',
        );
        return;
      }
      hash = sent;

      // Now that it is known, before anything irreversible. A run that dies
      // between here and the rename leaves a claim that can be proved.
      _db.claimIntakeFile(row.id, destPath: dest, hash: hash);

      afterCopy?.call(temp);

      if (!await _arrivedIntact(temp, expected: hash, mode: row.mode)) {
        await _deleteQuietly(temp);
        _settle(
          row,
          IntakeOutcome.failed,
          detail: 'The copy did not match the original, so nothing was moved.',
        );
        return;
      }

      await temp.rename(dest);
    } catch (_) {
      await _deleteQuietly(temp);
      rethrow;
    }

    if (row.mode == IntakeMode.move) {
      try {
        await source.delete();
      } catch (error) {
        // The music is in the sandbox and verified; the original is still
        // there too because something has it open. Reported as done with a
        // note, because it is done — and undo will step over it later rather
        // than putting a file back on top of one that never left.
        _settle(
          row,
          IntakeOutcome.done,
          destPath: dest,
          hash: hash,
          detail:
              'Copied in, but the original could not be removed: '
              '${_describe(error)}',
        );
        held.remember(dest, row.size, hash);
        return;
      }
    }

    _settle(row, IntakeOutcome.done, destPath: dest, hash: hash);
    held.remember(dest, row.size, hash);
  }

  /// Whether what landed at [temp] is what was sent, checked as hard as the
  /// next step requires.
  ///
  /// A **move** is about to delete the only other copy, so it reads the file
  /// back off the disk and compares it properly. Hashing bytes on their way
  /// past proves what was sent; only a read proves what arrived, and a copy
  /// that truncated or hit a bad sector must never be the reason somebody's
  /// original is deleted.
  ///
  /// A **copy** deletes nothing. Every original is still where it was, so the
  /// worst a bad landing can cost is one track that has to be brought in again
  /// — against a full extra read of the entire library, every time, for
  /// everyone. It checks the length instead, which is what catches the failures
  /// that actually happen here: a truncated write, a disk that filled up
  /// mid-transfer, a network share that dropped.
  Future<bool> _arrivedIntact(
    File temp, {
    required String expected,
    required IntakeMode mode,
  }) async {
    if (mode == IntakeMode.move) return await _hash(temp) == expected;
    return temp.existsSync() && temp.lengthSync() == _sentBytes;
  }

  /// Settles [row] from the claim a dead run left behind, if the claim can be
  /// made good. Returns whether the row is now decided.
  ///
  /// Cleans up after itself when it is not: a file at the claimed path whose
  /// bytes are wrong is the tail end of a transfer that never finished, and
  /// nothing else will ever look at it again.
  Future<bool> _reconcileClaim(
    IntakeRecord row,
    String claimed, {
    required Set<String> spokenFor,
    required _SandboxIndex held,
  }) async {
    final landed = File(claimed);
    if (!landed.existsSync()) return false;

    final hash = row.hash;
    if (hash != null && await _hash(landed) == hash) {
      // The bytes arrived and only the settle was lost. True of a move whose
      // source is now gone and of a copy whose source is still there, and in
      // both cases the work is done — repeating it would copy a file the
      // sandbox already holds and file it as a second version of itself.
      _settle(row, IntakeOutcome.done, destPath: claimed, hash: hash);
      held.remember(claimed, row.size, hash);
      return true;
    }

    if (hash == null &&
        !spokenFor.contains(_key(claimed)) &&
        _lengthOf(landed) == row.size) {
      // A claim staked without a hash, which is what a same-drive move leaves:
      // it never reads the file, so there was nothing to write down but the
      // destination.
      //
      // The length is conclusive here, and only here. Nothing ever appears at a
      // destination part-written — a rename is atomic, and a copy is assembled
      // under a `.part` name and renamed on only once it is whole — so a file
      // sitting at this path is a completed arrival rather than a stump. The
      // path was proved free before the claim was staked, and [spokenFor] has
      // already ruled out a later row having taken it since. That leaves this
      // row as the only thing that can have put a file of this length here.
      _settle(row, IntakeOutcome.done, destPath: claimed);
      held.remember(claimed, row.size, null);
      return true;
    }

    if (spokenFor.contains(_key(claimed))) {
      // A later row in the same batch claimed this path and settled on it, so
      // what is here is somebody else's finished work. Left alone; this row
      // goes back through the ordinary path and picks a name of its own.
      return false;
    }

    await _deleteQuietly(landed);
    return false;
  }

  /// The rename that turns a same-drive move into an instant one.
  ///
  /// Wrapped only so that a test can make it fail the way a junction, a
  /// mounted folder or a `subst` drive makes it fail on a real machine — a
  /// path that shares a root with the sandbox and is a different filesystem
  /// underneath. That fallback is the one place where being wrong deletes an
  /// original that never arrived, so it has to be reachable from a test.
  Future<void> _renameOnto(File file, String destination) async {
    if (refuseRenames) {
      throw FileSystemException(
        'The file could not be renamed across this boundary.',
        file.path,
      );
    }
    await file.rename(destination);
  }

  /// Copies with a hand-rolled loop rather than [File.copy], and returns the
  /// SHA-256 of everything it read.
  ///
  /// Three things `copy` cannot do: report how far it has got, stop, and tell
  /// you what went past. All three matter here — a single FLAC is a noticeable
  /// fraction of a small intake, Stop that waits for the current file is Stop
  /// that appears not to work, and the hash is what makes this the *only* pass
  /// over the file rather than the middle one of three.
  ///
  /// The loop reads one block ahead of itself. The obvious version alternates
  /// strictly — read, write, read, write — so the drive is idle for the whole
  /// of every write and the whole of every hash, which on a copy between two
  /// disks throws away half the available throughput for nothing. Issuing the
  /// next read *before* awaiting the current write costs one extra buffer and
  /// keeps both ends busy.
  Future<String> _copyBytes(File source, File target) async {
    Digest? digest;
    final sink = sha256.startChunkedConversion(
      ChunkedConversionSink<Digest>.withCallback((digests) {
        digest = digests.single;
      }),
    );

    wholeFileReads++;
    final input = await source.open();
    RandomAccessFile? output;
    var written = 0;
    try {
      output = await target.open(mode: FileMode.writeOnly);

      var buffer = Uint8List(_copyChunk);
      var spare = Uint8List(_copyChunk);
      var read = await input.readInto(buffer);

      while (read > 0) {
        // Started now, finished after this block has been written: the drive
        // fetches the next megabytes while these ones are being hashed and
        // handed to the filesystem.
        final ahead = input.readInto(spare);

        sink.add(Uint8List.sublistView(buffer, 0, read));
        await output.writeFrom(buffer, 0, read);
        written += read;
        _currentBytes += read;
        _notify();

        final next = await ahead;
        if (_cancelled) break;

        final swap = buffer;
        buffer = spare;
        spare = swap;
        read = next;
      }

      await output.flush();
    } finally {
      await output?.close();
      await input.close();
      sink.close();
    }

    _sentBytes = written;
    final result = digest;
    if (result == null) {
      throw StateError('SHA-256 produced no digest for ${source.path}');
    }
    return result.toString();
  }

  /// How many bytes the last [_copyBytes] actually wrote, which is what a copy
  /// checks the landed file against. Held here rather than returned alongside
  /// the hash because every other caller wants only the hash.
  int _sentBytes = 0;

  /// Four megabytes, doubled by the read-ahead above.
  ///
  /// The old buffer was one. On a modern drive a 1 MB read is over before the
  /// request has finished being scheduled, so the loop spent its time in
  /// syscalls rather than in transfers; four is large enough for the queue to
  /// stay deep and small enough that Stop still lands inside a second.
  static const _copyChunk = 4 << 20;

  /// The path this file should take, and whether the file already sitting
  /// there is in fact the same song.
  ///
  /// A destination occupied by identical bytes is a duplicate the index did not
  /// know about — a file the sandbox holds under an extension the scanner does
  /// not index, say. Anything else gets ` (2)`.
  ///
  /// Length is compared before anything is read, which is what keeps this cheap
  /// on the case it exists for. Two different songs filed under one name is the
  /// ordinary collision — a compilation appearing on two rips, the same title
  /// on two albums — and they are almost never the same length, so the question
  /// is usually settled by a `stat` rather than by reading two whole files.
  ///
  /// It returns the hash when it had to work one out, so the caller does not
  /// pay for it twice.
  Future<({String path, String? duplicateOf, String? hash})> _freeDestination(
    String wanted,
    int size,
    String? hash,
    File source,
  ) async {
    var known = hash;
    var candidate = wanted;
    for (var attempt = 2; attempt < 1000; attempt++) {
      final occupant = File(candidate);
      if (!occupant.existsSync()) {
        return (path: candidate, duplicateOf: null, hash: known);
      }

      try {
        if (occupant.lengthSync() == size) {
          known ??= await _hash(source);
          if (await _hash(occupant) == known) {
            return (path: candidate, duplicateOf: candidate, hash: known);
          }
        }
      } catch (_) {
        // Unreadable, so it cannot be shown to be the same song. Treated as
        // occupied, which costs a redundant copy and risks nothing.
      }

      candidate = withCopySuffix(wanted, attempt);
    }
    throw const IntakeException(
      'A thousand files already claim this name in the library.',
    );
  }

  // ------------------------------------------------------------------- undo

  /// Puts a move batch back where it came from.
  ///
  /// Only a move. Undoing a copy would mean deleting files from the sandbox
  /// while every original sits untouched where it always was, which is not a
  /// reversal of anything — it is cleanup, and it belongs behind the word that
  /// describes it, with the warnings that word earns.
  ///
  /// Returns how many files were put back.
  Future<int> undo(String batchId) async {
    if (_running) {
      throw const IntakeException(
        'An intake is running. Stop it before undoing anything.',
      );
    }

    final batch = _db.intakeBatch(batchId);
    if (batch == null) {
      throw IntakeException('There is no intake with the id $batchId.');
    }
    if (batch.mode != IntakeMode.move) {
      throw const IntakeException(
        'These files were copied, so their originals never left. Undo has '
        'nothing to put back.',
      );
    }

    var restored = 0;
    for (final row in _db.intakeFiles(batchId, outcome: IntakeOutcome.done)) {
      final dest = row.destPath;
      if (dest == null) continue;

      final landed = File(dest);
      if (!landed.existsSync()) continue;

      final home = File(row.sourcePath);
      if (home.existsSync()) {
        // Something is already there — most likely the original, because the
        // delete after the copy failed and the row said so. Putting a file
        // back over it would destroy whatever it is.
        continue;
      }

      try {
        await home.parent.create(recursive: true);
        await _putBack(landed, home);
      } catch (_) {
        // Left in the sandbox with its row intact, so undo can be tried again
        // once whatever is holding the file lets go.
        continue;
      }

      // Back to pending: nothing was ultimately done to this file, and the row
      // has to stop counting as a file that was dealt with. Left settled it
      // would sit in `knownIntakeSources` forever, and the music the person
      // just asked to have back would never be offered for intake again.
      _db.settleIntakeFile(row.id, outcome: IntakeOutcome.pending);
      restored++;

      _pruneEmptyParents(landed.parent);
    }

    _db.finishIntake(batchId, IntakeState.undone);
    _notify(immediate: true);
    return restored;
  }

  /// Moves a file out of the sandbox, by rename where that works and by a
  /// verified copy where it does not — the same care in reverse, because
  /// putting music back is as much a transfer as taking it in was.
  Future<void> _putBack(File landed, File home) async {
    if (!alwaysTransferBytes && _sameVolume(landed.path, home.path)) {
      try {
        await _renameOnto(landed, home.path);
        return;
      } on FileSystemException {
        // Falls through to the copy.
      }
    }

    final temp = _partFile(home.parent.path);
    try {
      // The hash comes off the bytes as they are read rather than from a pass
      // of its own, exactly as the way in does. The read-back below stays:
      // putting a file back ends with the sandbox's copy being deleted, so
      // this is a case where only what *arrived* will do.
      final hash = await _copyBytes(landed, temp);
      if (await _hash(temp) != hash) {
        throw const IntakeException(
          'The restored copy did not match, so the file was left in the '
          'library.',
        );
      }
      await temp.rename(home.path);
    } catch (_) {
      await _deleteQuietly(temp);
      rethrow;
    }
    await landed.delete();
  }

  /// Removes the album and artist folders a restored file leaves behind, if
  /// nothing else is in them.
  ///
  /// Two levels and no further. A destination is always
  /// `sandbox\Artist\Album\file`, so two is as far up as an empty folder can
  /// possibly have been created by this — and a loop with a stop condition it
  /// derives from the path is a loop that deletes the sandbox on the day the
  /// path is not what it expects.
  void _pruneEmptyParents(Directory album) {
    var directory = album;
    for (var level = 0; level < 2; level++) {
      try {
        if (directory.listSync().isNotEmpty) return;
        final parent = directory.parent;
        directory.deleteSync();
        directory = parent;
      } catch (_) {
        return;
      }
    }
  }

  // ---------------------------------------------------------------- reading

  /// Everything the chosen places hold, place by place.
  ///
  /// Files already inside the sandbox, and files a previous intake has already
  /// decided about, are counted and left out. Places nested inside each other
  /// are handled by remembering every path seen: ticking `D:\Music` and
  /// `D:\Music\Live` should not offer to move the same file twice.
  Future<List<_Haul>> _gather(
    List<MusicPlace> places, {
    required String sandboxPath,
  }) async {
    final known = {for (final source in _db.knownIntakeSources()) _key(source)};
    final seen = <String>{};
    final hauls = <_Haul>[];

    for (final place in places) {
      final files = <({String path, int size})>[];
      var knownFiles = 0;
      var knownBytes = 0;

      if (!_isInside(place.path, sandboxPath)) {
        await for (final entity in _walk(place.path)) {
          if (!isSupportedAudioFile(entity.path)) continue;
          if (p.basename(entity.path).startsWith('.')) continue;
          if (_isInside(entity.path, sandboxPath)) continue;

          final key = _key(entity.path);
          if (!seen.add(key)) continue;

          final int size;
          try {
            size = entity.statSync().size;
          } catch (_) {
            // Unreadable now is unreadable in a minute. Left out of the plan
            // rather than promised and then failed.
            continue;
          }
          if (size <= 0) continue;

          if (known.contains(key)) {
            knownFiles++;
            knownBytes += size;
            continue;
          }

          files.add((path: p.normalize(p.absolute(entity.path)), size: size));

          // The only thing this phase can honestly report. It is also the only
          // thing worth reporting: a number climbing past four thousand is how
          // somebody watching a folder full of music can tell the app is
          // reading it rather than sitting there. Coalesced by the same ticker
          // as everything else, so a walk that finds a thousand files a second
          // still repaints ten times.
          if (_running) {
            _foundFiles++;
            _currentPath = entity.path;
            _notify();
          }
        }
      }

      files.sort((a, b) => a.path.compareTo(b.path));
      hauls.add(
        _Haul(
          place: place,
          files: files,
          knownFiles: knownFiles,
          knownBytes: knownBytes,
        ),
      );
    }

    return hauls;
  }

  Stream<File> _walk(String root) {
    final directory = Directory(root);
    if (!directory.existsSync()) return const Stream.empty();

    return directory
        .list(recursive: true, followLinks: false)
        .handleError(
          (Object _) {},
          test: (error) => error is FileSystemException,
        )
        .where((entity) => entity is File)
        .cast<File>();
  }

  /// What the sandbox already holds, indexed by length and hashed on demand.
  ///
  /// This used to hash every file in the library before a single byte moved,
  /// so bringing a second folder in to a 40 GB collection began with reading
  /// all 40 GB — minutes of work behind a screen that had not yet said
  /// anything. It is now a walk that only ever calls `stat`.
  ///
  /// The question being answered is "does the sandbox already hold these exact
  /// bytes?", and identical bytes are identical in length. So the length is
  /// enough to rule a file out, and only the handful of files that share a
  /// length with something arriving are ever read — by [_SandboxIndex.holderOf],
  /// at the moment the question is actually asked, and once each.
  ///
  /// Hashes the scanner already knows are still seeded in, so the files it has
  /// indexed cost nothing at all when they do come up.
  Future<_SandboxIndex> _indexSandbox(Directory sandbox) async {
    final held = _SandboxIndex(onRead: () => wholeFileReads++);
    final indexed = _db.sourceFileStates();

    await for (final file in _walk(sandbox.path)) {
      final name = p.basename(file.path);

      if (_temporary.hasMatch(name)) {
        // Left by a run that died mid-copy. A completed copy is renamed into
        // place, so anything still wearing this name is incomplete by
        // definition and is safe — necessary, even — to remove.
        await _deleteQuietly(file);
        continue;
      }

      if (!isSupportedAudioFile(file.path)) continue;
      if (name.startsWith('.')) continue;

      try {
        final stat = file.statSync();
        final row = indexed[file.path];
        final fresh =
            row != null &&
            row.size == stat.size &&
            row.modifiedMs == stat.modified.millisecondsSinceEpoch;
        held.remember(file.path, stat.size, fresh ? row.hash : null);
      } catch (_) {
        // A file we cannot stat cannot be shown to be a duplicate of anything.
        // The cost of leaving it out is one redundant copy; the cost of
        // guessing would be an original deleted for a match that was never
        // established.
      }
    }

    return held;
  }

  // ------------------------------------------------------------ bookkeeping

  /// Files it into the live feed, newest first, and keeps both lists bounded.
  ///
  /// Failures are kept in a list of their own as well as in the feed. In the
  /// feed alone, the one error in a four thousand file run would scroll out
  /// behind two hundred successes long before anybody thought to look for it —
  /// which is precisely the case the feed exists for.
  void _record(IntakeEvent event) {
    _log.insert(0, event);
    if (_log.length > _logLimit) _log.removeLast();

    if (event.outcome != IntakeOutcome.failed) return;
    if (_problems.length >= _problemLimit) {
      _problemsDropped++;
      return;
    }
    _problems.add(event);
  }

  void _settle(
    IntakeRecord row,
    IntakeOutcome outcome, {
    String? destPath,
    String? hash,
    String? detail,
  }) {
    _db.settleIntakeFile(
      row.id,
      outcome: outcome,
      destPath: destPath,
      hash: hash,
      detail: detail,
    );

    switch (outcome) {
      case IntakeOutcome.done:
        _doneFiles++;
      case IntakeOutcome.duplicate:
        _duplicateFiles++;
      case IntakeOutcome.failed:
        _failedFiles++;
      case IntakeOutcome.skipped:
        _skippedFiles++;
      case IntakeOutcome.pending:
        break;
    }

    _record(
      IntakeEvent(
        at: DateTime.now(),
        outcome: outcome,
        sourcePath: row.sourcePath,
        destPath: destPath,
        detail: detail,
      ),
    );

    _settledBytes += row.size;
    _currentBytes = 0;
    _notify();
  }

  /// The place a file came from, so its tags can fall back to folder names
  /// without labelling a song after the drive it lived on.
  String? _rootFor(String path, List<String> roots) {
    String? best;
    for (final root in roots) {
      if (!_isInside(path, root)) continue;
      if (best == null || root.length > best.length) best = root;
    }
    return best;
  }

  /// Same drive letter, compared without case.
  ///
  /// The crude test, on purpose. It is right about the case that matters — one
  /// drive, where a move is a rename — and where it is wrong it is wrong in
  /// the direction that costs time rather than data: a junction or a mounted
  /// folder shares a root, the rename fails, and the copy path picks it up. On
  /// anything but Windows every path shares the root `/` and the same fallback
  /// carries the whole load.
  bool _sameVolume(String a, String b) {
    final rootA = p.rootPrefix(p.absolute(a));
    final rootB = p.rootPrefix(p.absolute(b));
    if (rootA.isEmpty || rootB.isEmpty) return false;
    return rootA.toLowerCase() == rootB.toLowerCase();
  }

  bool _isInside(String path, String parent) {
    final child = _key(path);
    final root = _key(parent);
    if (child == root) return true;
    final prefix = root.endsWith(p.separator) ? root : '$root${p.separator}';
    return child.startsWith(prefix);
  }

  /// Windows compares paths without case, and two rows differing only in case
  /// are one file. Elsewhere they are genuinely two.
  String _key(String path) {
    final absolute = p.normalize(p.absolute(path));
    return Platform.isWindows ? absolute.toLowerCase() : absolute;
  }

  /// Somewhere to put bytes that are not yet worth keeping.
  ///
  /// In the folder the file is headed for, so that the last step is a rename
  /// inside one directory — which is atomic — rather than a second transfer.
  /// The name is kept short on purpose: the destination may already be close
  /// to the path limit, and a temporary name longer than the real one would
  /// fail exactly the transfers that were hardest to fit.
  File _partFile(String directory) =>
      File(p.join(directory, '~${pid}_${_tempCounter++}.part'));

  /// [hashFile], counted. Every whole-file read in this class goes through
  /// here or through [_copyBytes]; see [wholeFileReads].
  Future<String> _hash(File file) {
    wholeFileReads++;
    return hashFile(file);
  }

  /// The length of a file, or -1 if it cannot be asked. Never equal to a row's
  /// size, so an unreadable file can never be mistaken for a completed one.
  int _lengthOf(File file) {
    try {
      return file.lengthSync();
    } catch (_) {
      return -1;
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } catch (_) {
      // A temporary file in a folder this app owns. The next run sweeps it.
    }
  }

  String _describe(Object error) {
    if (error is FileSystemException) {
      return error.osError?.message ?? error.message;
    }
    if (error is IntakeException) return error.message;
    return error.toString();
  }

  /// Ten notifications a second, however many files settle in between.
  ///
  /// A run reports every chunk of every file, which is thousands of updates a
  /// second. Turning each into a listener notification rebuilds the window far
  /// faster than it can paint, and on Windows the churn also floods the
  /// accessibility bridge — the transfer then looks frozen while it is in fact
  /// at its busiest.
  void _startTicker() {
    _ticker?.cancel();
    _pendingNotification = false;
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!_pendingNotification) return;
      _pendingNotification = false;
      notifyListeners();
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
    _pendingNotification = false;
  }

  void _notify({bool immediate = false}) {
    if (_disposed) return;
    if (immediate || _ticker == null) {
      _pendingNotification = false;
      notifyListeners();
      return;
    }
    _pendingNotification = true;
  }

  @override
  void dispose() {
    _disposed = true;
    _stopTicker();
    super.dispose();
  }
}

/// One file the sandbox holds, and its hash once anybody has needed it.
class _Held {
  _Held(this.path, this.hash);
  final String path;
  String? hash;
}

/// The sandbox's contents, arranged so that the common answer is free.
///
/// Duplicate detection asks one question of every file arriving: *is this
/// already in there?* The old index answered it from a map of hashes, which
/// meant every file on both sides had to be read before the first one could be
/// asked about. This one answers "no" from the length alone — which is the
/// answer almost every time, and always the answer on a first intake, where
/// the sandbox is empty.
///
/// Nothing here is a heuristic. Identical bytes have identical lengths, so a
/// length that matches nothing is a proof of absence rather than a guess at
/// one; a length that does match is where the reading starts, and each file is
/// read at most once however many times it is asked about.
class _SandboxIndex {
  _SandboxIndex({required this.onRead});

  /// Called before each whole-file read, so the service's [wholeFileReads]
  /// covers the reads that happen in here as well as its own.
  final void Function() onRead;

  final Map<int, List<_Held>> _bySize = {};

  /// Whether anything of this length is in the sandbox at all.
  ///
  /// False means no file in there can possibly be these bytes, which is the
  /// whole saving: the caller does not have to read the file it is holding.
  bool couldHold(int size) => _bySize.containsKey(size);

  /// Files it now holds, including ones this run has just put there.
  ///
  /// [hash] is allowed to be null. A same-drive move never learns the hash —
  /// that is the point of it — and the file still has to be indexed, because a
  /// second copy of the same song arriving later must be recognised as one.
  /// The hash is worked out then, if it is ever needed.
  void remember(String path, int size, String? hash) {
    (_bySize[size] ??= <_Held>[]).add(_Held(path, hash));
  }

  /// The path holding exactly these bytes, or null.
  ///
  /// Only files of the right length are considered, and each is read at most
  /// once — the hash is kept on the entry afterwards. Files that have gone
  /// away since the walk are dropped as they are found, which is also how the
  /// old index's stale entries were handled.
  Future<String?> holderOf(String hash, int size) async {
    final candidates = _bySize[size];
    if (candidates == null) return null;

    for (var i = 0; i < candidates.length; i++) {
      final entry = candidates[i];
      final file = File(entry.path);
      if (!file.existsSync()) {
        candidates.removeAt(i--);
        continue;
      }

      var known = entry.hash;
      if (known == null) {
        try {
          onRead();
          known = await hashFile(file);
        } catch (_) {
          // Unreadable, so it cannot be shown to be the same song. Dropped
          // rather than retried on every subsequent file of this length.
          candidates.removeAt(i--);
          continue;
        }
        entry.hash = known;
      }

      if (known == hash) return entry.path;
    }

    if (candidates.isEmpty) _bySize.remove(size);
    return null;
  }
}

class _Haul {
  const _Haul({
    required this.place,
    required this.files,
    required this.knownFiles,
    required this.knownBytes,
  });

  final MusicPlace place;
  final List<({String path, int size})> files;
  final int knownFiles;
  final int knownBytes;
}

/// Half-written copies, named so that nothing mistakes one for music.
final _temporary = RegExp(r'^~\d+_\d+\.part$');

/// What the sandbox can be promised, established the cheap way first.
///
/// The probe comes before the shell. Writing a few bytes into the folder and
/// removing them again is local, needs no external tool and no permission
/// beyond the one being tested, and it answers the question that actually
/// blocks an intake: whether anything can be put here at all. Only if that
/// succeeds is it worth asking a command-line utility how much room there is —
/// and if that utility is absent or forbidden, the answer is an honest
/// "unknown" on a folder already known to be writable, rather than a silent
/// downgrade of what the consent screen recommends.
Future<SandboxRoom> measureSandboxRoom(String path) async {
  // Named like every other scratch file this writes, so that a probe orphaned
  // by a crash is swept up by the next run rather than sitting in somebody's
  // music folder forever.
  final stamp = DateTime.now().microsecondsSinceEpoch;
  final probe = File(p.join(path, '~${pid}_$stamp.part'));
  try {
    await Directory(path).create(recursive: true);
    await probe.writeAsBytes(const [0], flush: true);
  } catch (_) {
    return const SandboxRoom(writable: false, freeBytes: null);
  } finally {
    try {
      if (probe.existsSync()) await probe.delete();
    } catch (_) {
      // A probe left behind is litter in a folder this app owns, and the next
      // run's sweep collects it. It is not a reason to call the drive unusable.
    }
  }

  return SandboxRoom(writable: true, freeBytes: await freeSpaceOn(path));
}

/// Free space on the drive [path] lives on, or null if it cannot be found out.
///
/// Asked of the operating system through a command rather than through the
/// Win32 call that answers it directly, because reaching `GetDiskFreeSpaceEx`
/// would mean a foreign-function dependency this app does not otherwise carry,
/// for one number read once on one screen. The cost is a process launch, and
/// the failure mode is null — which the consent screen shows as unknown rather
/// than as room to spare.
Future<int?> freeSpaceOn(String path) async {
  try {
    if (Platform.isWindows) {
      final result = await Process.run('fsutil', [
        'volume',
        'diskfree',
        p.rootPrefix(p.absolute(path)),
      ]).timeout(const Duration(seconds: 5));
      if (result.exitCode != 0) return null;

      // The first line carries the free bytes on every Windows this runs on,
      // in whatever language it is installed in. It is cut at the bracket
      // first: newer builds print a rounded `(114.9 GB)` after the number, and
      // stripping punctuation from the whole line would splice those digits on
      // to the end of the answer.
      for (final line in '${result.stdout}'.split('\n')) {
        final digits = line.split('(').first.replaceAll(RegExp(r'[^0-9]'), '');
        if (digits.isEmpty) continue;
        return int.tryParse(digits);
      }
      return null;
    }

    final result = await Process.run('df', [
      '-Pk',
      path,
    ]).timeout(const Duration(seconds: 5));
    if (result.exitCode != 0) return null;
    final lines = '${result.stdout}'.trim().split('\n');
    if (lines.length < 2) return null;
    final columns = lines[1].split(RegExp(r'\s+'));
    if (columns.length < 4) return null;
    final blocks = int.tryParse(columns[3]);
    return blocks == null ? null : blocks * 1024;
  } catch (_) {
    return null;
  }
}
