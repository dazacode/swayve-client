/// The record of music being brought into the sandbox.
///
/// Intake is the one operation in this app that touches files somebody else
/// owns — everything else reads them, indexes them, or makes a smaller copy
/// somewhere private. Moving a stranger's music around their own computer is
/// not something to do from memory, so it is written down as it happens: what
/// was where, what it became, and whether it worked.
///
/// That record buys three things, and each of them is the reason a person can
/// be asked to say yes to this at all:
///
/// * **Undo.** A batch can be reversed file by file, because every move knows
///   where it came from.
/// * **Resume.** Closing the app halfway through a 40 GB intake is a thing
///   people do. The next launch continues rather than starting again, and
///   never moves the same file twice.
/// * **An honest account afterwards.** "3,102 songs from D:\Music" is a claim,
///   and this is what backs it up — including the files that did not make it,
///   which is the half a progress bar is happy to forget.
library;

/// Whether the originals were left behind.
///
/// The distinction outlives the transfer. Cleaning up inside the sandbox is a
/// very different proposition depending on which of these ran: after a [copy]
/// every original is still sitting where it always was, and the sandbox is a
/// second copy that can be treated roughly. After a [move] the sandbox holds
/// the only copy, and cleanup owes the user more care and a fuller warning.
enum IntakeMode {
  /// Originals stay where they are. Costs the library's size again in disk.
  copy,

  /// Originals are relinquished to the sandbox. Free and instant within one
  /// drive, where it is a rename rather than a transfer of bytes.
  move;

  String get label => switch (this) {
        IntakeMode.copy => 'Copy',
        IntakeMode.move => 'Move',
      };
}

/// Which part of a run is happening.
///
/// A transfer is not the only thing that takes time, and for a while it was the
/// only thing that showed. Counting four thousand files takes seconds, indexing
/// a sandbox that already holds music takes longer, and both happen *before*
/// the first byte moves — so a screen that only knows about bytes has nothing
/// to say during either, and says it by sitting at zero.
///
/// That is the specific failure this enum exists to end: not a slow transfer,
/// but a transfer nobody can tell is happening. Every phase below is a sentence
/// the progress screen can put on the glass.
enum IntakePhase {
  /// Walking the chosen places and writing the plan down. There is no
  /// denominator yet — the count *is* the work — so this phase reports a
  /// running total rather than a fraction.
  preparing,

  /// Reading what the sandbox already holds, so nothing is brought in twice.
  /// Free on a first run, where the folder is empty.
  checking,

  /// Bytes moving, or files being renamed. The only phase with a real bar.
  transferring,

  /// The transfer is over and the library is being read back, which is what
  /// turns files on a disk into songs in the app. Deliberately a phase of this
  /// run rather than something that happens afterwards in silence: it is
  /// minutes of work on a real library, and a "done" screen shown on top of it
  /// is the app claiming to have finished while the disk is still going.
  indexing;

  /// Whether this phase can honestly draw a proportion.
  bool get hasFraction => this == IntakePhase.transferring;
}

/// What happened to one file.
enum IntakeOutcome {
  /// Chosen, not yet attempted. Rows sit here so an interrupted run knows
  /// exactly what it had left to do.
  pending,

  /// In the sandbox.
  done,

  /// Not brought in, because the sandbox already holds these exact bytes.
  /// Deliberately not a failure: it is the single most common thing a person
  /// with music in five folders is about to discover, and the file is left
  /// untouched where it was rather than being destroyed on their behalf.
  duplicate,

  /// Could not be brought in — locked by another program, permission refused,
  /// the drive disappeared. The original is untouched.
  failed,

  /// Passed over before it was attempted, because the run was cancelled.
  skipped;

  bool get isSettled => this != IntakeOutcome.pending;
}

/// How a batch ended.
enum IntakeState { running, done, cancelled, undone }

/// One file's journey into the sandbox.
class IntakeRecord {
  const IntakeRecord({
    required this.id,
    required this.batch,
    required this.sourcePath,
    required this.mode,
    required this.outcome,
    required this.size,
    this.destPath,
    this.hash,
    this.detail,
    required this.at,
  });

  final int id;
  final String batch;

  /// Where the file was before intake. After a successful move nothing is
  /// here any more, which is precisely why it has to be remembered.
  final String sourcePath;

  /// Where it landed. Null until it has.
  final String? destPath;

  /// The content hash, once known. This is what makes a duplicate a duplicate,
  /// and what verifies a cross-drive copy arrived intact before the original
  /// is released.
  final String? hash;

  final int size;
  final IntakeMode mode;
  final IntakeOutcome outcome;

  /// The reason, when [outcome] needs one — the OS error for a failure, or the
  /// path of the copy already held for a duplicate.
  final String? detail;

  final DateTime at;

  /// Whether reversing this row would put a file back.
  ///
  /// Only a completed move is worth undoing. A copy's original never left, so
  /// undoing it means deleting what the sandbox holds rather than restoring
  /// anything — handled separately, and not by pretending it is the same act.
  bool get isReversibleMove =>
      outcome == IntakeOutcome.done && mode == IntakeMode.move;

  IntakeRecord copyWith({
    String? destPath,
    String? hash,
    IntakeOutcome? outcome,
    String? detail,
  }) =>
      IntakeRecord(
        id: id,
        batch: batch,
        sourcePath: sourcePath,
        destPath: destPath ?? this.destPath,
        hash: hash ?? this.hash,
        size: size,
        mode: mode,
        outcome: outcome ?? this.outcome,
        detail: detail ?? this.detail,
        at: at,
      );
}

/// One run of intake: a set of places, a mode, and everything that came of it.
class IntakeBatch {
  const IntakeBatch({
    required this.id,
    required this.mode,
    required this.state,
    required this.roots,
    required this.startedAt,
    this.finishedAt,
    this.totalFiles = 0,
    this.totalBytes = 0,
    this.doneFiles = 0,
    this.doneBytes = 0,
    this.duplicateFiles = 0,
    this.failedFiles = 0,
  });

  final String id;
  final IntakeMode mode;
  final IntakeState state;

  /// The places the user ticked, kept so the batch can name itself afterwards
  /// without inferring a common ancestor from a few thousand paths.
  final List<String> roots;

  final DateTime startedAt;
  final DateTime? finishedAt;

  final int totalFiles;
  final int totalBytes;
  final int doneFiles;
  final int doneBytes;
  final int duplicateFiles;
  final int failedFiles;

  bool get isRunning => state == IntakeState.running;

  /// Whether "Undo" should be offered for this batch.
  ///
  /// A copy is not offered one. Undoing it would mean deleting files from the
  /// sandbox while identical originals sit untouched elsewhere — which is not
  /// an undo, it is cleanup, and it belongs behind the word that describes it.
  bool get canUndo =>
      mode == IntakeMode.move &&
      doneFiles > 0 &&
      (state == IntakeState.done || state == IntakeState.cancelled);

  /// How far along, or null when there is nothing to be a fraction of.
  double? get fraction {
    if (totalBytes > 0) return (doneBytes / totalBytes).clamp(0.0, 1.0);
    if (totalFiles > 0) return (doneFiles / totalFiles).clamp(0.0, 1.0);
    return null;
  }
}
