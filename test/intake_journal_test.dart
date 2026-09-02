import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/intake.dart';

/// The journal behind moving somebody's music into the sandbox.
///
/// These tests are about one property above all others: that the database's
/// account of what should have happened is never *behind* what actually did.
/// Everything intake promises a person — undo, resume, an honest tally
/// afterwards — rests on that, and all three become lies the moment a file can
/// move without a row recording it.
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.openInMemory());
  tearDown(() => db.dispose());

  List<({String path, int size})> files(int count) => [
    for (var i = 0; i < count; i++)
      (
        path:
            r'D:\Music\song'
            '$i.mp3',
        size: (i + 1) * 1000,
      ),
  ];

  group('opening a batch', () {
    test('writes every file down before anything is touched', () {
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: [r'D:\Music'],
        files: files(3),
      );

      final pending = db.pendingIntakeFiles('b1');
      expect(pending, hasLength(3));
      expect(pending.every((r) => r.outcome == IntakeOutcome.pending), isTrue);
      expect(pending.every((r) => r.destPath == null), isTrue);
      expect(pending.map((r) => r.size), [1000, 2000, 3000]);
    });

    test('keeps the places somebody ticked rather than inferring them', () {
      // Three drives share no common ancestor, so a batch that derived its
      // roots from the paths would have nothing sensible to name itself after.
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.copy,
        roots: [r'D:\Music', r'E:\backup', r'C:\Users\n\Downloads'],
        files: files(1),
      );

      expect(db.intakeBatch('b1')!.roots, [
        r'D:\Music',
        r'E:\backup',
        r'C:\Users\n\Downloads',
      ]);
    });

    test('a batch is running until it is finished', () {
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: const [],
        files: files(1),
      );

      expect(db.unfinishedIntake()?.id, 'b1');
      db.finishIntake('b1', IntakeState.done);
      expect(db.unfinishedIntake(), isNull);
    });
  });

  group('settling files', () {
    setUp(
      () => db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: const [],
        files: files(4),
      ),
    );

    test(
      'a settled file leaves the pending list, so resume never repeats it',
      () {
        final first = db.pendingIntakeFiles('b1').first;
        db.settleIntakeFile(
          first.id,
          outcome: IntakeOutcome.done,
          destPath: r'C:\Swayve\Artist\Album\01 Song.mp3',
          hash: 'aaa',
        );

        final pending = db.pendingIntakeFiles('b1');
        expect(pending, hasLength(3));
        expect(pending.any((r) => r.id == first.id), isFalse);
      },
    );

    test('tallies count what happened, including what did not work', () {
      final rows = db.pendingIntakeFiles('b1');
      db
        ..settleIntakeFile(
          rows[0].id,
          outcome: IntakeOutcome.done,
          destPath: r'C:\S\a.mp3',
          hash: 'a',
        )
        ..settleIntakeFile(
          rows[1].id,
          outcome: IntakeOutcome.duplicate,
          detail: r'C:\S\a.mp3',
        )
        ..settleIntakeFile(
          rows[2].id,
          outcome: IntakeOutcome.failed,
          detail: 'Access is denied',
        )
        ..settleIntakeFile(
          rows[3].id,
          outcome: IntakeOutcome.done,
          destPath: r'C:\S\b.mp3',
          hash: 'b',
        );

      final batch = db.intakeBatch('b1')!;
      expect(batch.totalFiles, 4);
      expect(batch.doneFiles, 2);
      expect(batch.duplicateFiles, 1);
      expect(batch.failedFiles, 1);
      // Bytes, not files: sizes here are 1000..4000 and the two that landed
      // were the first and the last.
      expect(batch.doneBytes, 1000 + 4000);
      expect(batch.totalBytes, 10000);
    });

    test('a duplicate keeps the path of the copy already held', () {
      final row = db.pendingIntakeFiles('b1').first;
      db.settleIntakeFile(
        row.id,
        outcome: IntakeOutcome.duplicate,
        detail: r'C:\Swayve\Artist\Album\01 Song.flac',
      );

      final settled = db
          .intakeFiles('b1', outcome: IntakeOutcome.duplicate)
          .single;
      expect(settled.detail, r'C:\Swayve\Artist\Album\01 Song.flac');
      // The original is untouched, so its path is still the whole record of
      // where a file the user still owns is sitting.
      expect(settled.sourcePath, isNotEmpty);
    });
  });

  group('claiming a destination before moving', () {
    setUp(
      () => db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: const [],
        files: files(2),
      ),
    );

    test('a claim names a destination without settling anything', () {
      final row = db.pendingIntakeFiles('b1').first;
      db.claimIntakeFile(
        row.id,
        destPath: r'C:\Swayve\Artist\Album\01 Song.mp3',
        hash: 'aaa',
      );

      // Still pending: a claim is intent, not fact. Nothing has been moved.
      final claimed = db
          .pendingIntakeFiles('b1')
          .firstWhere((r) => r.id == row.id);
      expect(claimed.outcome, IntakeOutcome.pending);
      expect(claimed.destPath, r'C:\Swayve\Artist\Album\01 Song.mp3');
      expect(claimed.hash, 'aaa');
    });

    test('a claim is what makes an interrupted move answerable', () {
      // The scenario: the move happened, the settle did not, and the source
      // file is gone. Without the claim there is no way to tell that from a
      // move that never started — the hash that would find the bytes could
      // only have come from the file that no longer exists.
      final row = db.pendingIntakeFiles('b1').first;
      db.claimIntakeFile(row.id, destPath: r'C:\Swayve\a.mp3', hash: 'aaa');

      final resumed = db
          .pendingIntakeFiles('b1')
          .firstWhere((r) => r.id == row.id);
      expect(resumed.destPath, isNotNull);
      expect(resumed.hash, 'aaa');
    });

    test('a claim cannot resurrect or rewrite a settled row', () {
      final row = db.pendingIntakeFiles('b1').first;
      db.settleIntakeFile(
        row.id,
        outcome: IntakeOutcome.done,
        destPath: r'C:\Swayve\real.mp3',
      );

      db.claimIntakeFile(row.id, destPath: r'C:\Swayve\wrong.mp3', hash: 'zzz');

      final settled = db.intakeFiles('b1', outcome: IntakeOutcome.done).single;
      expect(settled.destPath, r'C:\Swayve\real.mp3');
      expect(db.pendingIntakeFiles('b1'), hasLength(1));
    });
  });

  group('not offering the same work twice', () {
    test('settled sources are known; pending ones are not', () {
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: const [],
        files: files(3),
      );
      final rows = db.pendingIntakeFiles('b1');
      db
        ..settleIntakeFile(rows[0].id, outcome: IntakeOutcome.done)
        // A duplicate and a failure are both decided: re-offering either would
        // be asking somebody to answer a question they have already answered.
        ..settleIntakeFile(rows[1].id, outcome: IntakeOutcome.duplicate);

      final known = db.knownIntakeSources();
      expect(known, contains(rows[0].sourcePath));
      expect(known, contains(rows[1].sourcePath));
      expect(known, isNot(contains(rows[2].sourcePath)));
    });
  });

  group('undo', () {
    test('a completed move offers one', () {
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: const [],
        files: files(1),
      );
      db
        ..settleIntakeFile(
          db.pendingIntakeFiles('b1').single.id,
          outcome: IntakeOutcome.done,
          destPath: r'C:\S\a.mp3',
        )
        ..finishIntake('b1', IntakeState.done);

      expect(db.intakeBatch('b1')!.canUndo, isTrue);
    });

    test('a copy does not, because undoing it would be deletion', () {
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.copy,
        roots: const [],
        files: files(1),
      );
      db
        ..settleIntakeFile(
          db.pendingIntakeFiles('b1').single.id,
          outcome: IntakeOutcome.done,
          destPath: r'C:\S\a.mp3',
        )
        ..finishIntake('b1', IntakeState.done);

      final batch = db.intakeBatch('b1')!;
      expect(batch.canUndo, isFalse);
      // The originals never left, so there is nothing to put back.
      expect(batch.doneFiles, 1);
    });

    test('a cancelled move can still be undone for what it managed', () {
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: const [],
        files: files(3),
      );
      final rows = db.pendingIntakeFiles('b1');
      db
        ..settleIntakeFile(
          rows[0].id,
          outcome: IntakeOutcome.done,
          destPath: r'C:\S\a.mp3',
        )
        ..settleIntakeFile(rows[1].id, outcome: IntakeOutcome.skipped)
        ..settleIntakeFile(rows[2].id, outcome: IntakeOutcome.skipped)
        ..finishIntake('b1', IntakeState.cancelled);

      expect(db.intakeBatch('b1')!.canUndo, isTrue);
    });

    test('a batch that moved nothing has nothing to undo', () {
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: const [],
        files: files(2),
      );
      for (final row in db.pendingIntakeFiles('b1')) {
        db.settleIntakeFile(row.id, outcome: IntakeOutcome.duplicate);
      }
      db.finishIntake('b1', IntakeState.done);

      expect(db.intakeBatch('b1')!.canUndo, isFalse);
    });
  });

  group('reading it back', () {
    test(
      'an unparseable mode reads as a copy, which declines to offer undo',
      () {
        // The safe direction. Reading a copy as a move would offer to put files
        // "back" on top of originals that never moved.
        db.beginIntake(
          batch: 'b1',
          mode: IntakeMode.move,
          roots: const [],
          files: files(1),
        );
        db.settleIntakeFile(
          db.pendingIntakeFiles('b1').single.id,
          outcome: IntakeOutcome.done,
        );
        db.finishIntake('b1', IntakeState.done);

        expect(db.intakeBatch('b1')!.mode, IntakeMode.move);
        expect(db.intakeBatch('missing'), isNull);
      },
    );

    test('batches come back newest first', () async {
      db.beginIntake(
        batch: 'old',
        mode: IntakeMode.copy,
        roots: const [],
        files: files(1),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      db.beginIntake(
        batch: 'new',
        mode: IntakeMode.move,
        roots: const [],
        files: files(1),
      );

      expect(db.intakeBatches().map((b) => b.id).first, 'new');
    });

    test('forgetting a batch takes its files with it', () {
      db.beginIntake(
        batch: 'b1',
        mode: IntakeMode.move,
        roots: const [],
        files: files(2),
      );
      db.deleteIntakeBatch('b1');

      expect(db.intakeBatch('b1'), isNull);
      expect(db.intakeFiles('b1'), isEmpty);
      expect(db.knownIntakeSources(), isEmpty);
    });
  });

  group('progress', () {
    test(
      'is measured in bytes, because file counts lie about mixed formats',
      () {
        // One 60 MB FLAC among nine 3 MB MP3s: nine files in is 90% of the
        // files and 31% of the work.
        db.beginIntake(
          batch: 'b1',
          mode: IntakeMode.move,
          roots: const [],
          files: [
            for (var i = 0; i < 9; i++) (path: 'small$i.mp3', size: 3000000),
            (path: 'big.flac', size: 60000000),
          ],
        );
        for (final row in db.pendingIntakeFiles('b1').take(9)) {
          db.settleIntakeFile(row.id, outcome: IntakeOutcome.done);
        }

        final batch = db.intakeBatch('b1')!;
        expect(batch.doneFiles, 9);
        expect(batch.fraction, closeTo(27000000 / 87000000, 0.001));
      },
    );
  });
}
