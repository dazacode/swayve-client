@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/intake.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/desktop/intake/intake_service.dart';
import 'package:music_sync/desktop/intake/music_place.dart';
import 'package:path/path.dart' as p;

/// How many times an intake reads the files it is given.
///
/// This is the whole of why setting up a library took as long as it did, and
/// none of it was visible from the outside: every test next door passed just as
/// happily when the service read each file three times over — once to hash it,
/// once to copy it, once to check what landed — because all three passes
/// produce identical results on disk. The only difference was the wait, and a
/// wait is not something the rest of the suite can see.
///
/// So it is counted. `wholeFileReads` covers every pass over a whole file the
/// service makes, including the ones inside its sandbox index, and the numbers
/// below are exact rather than upper bounds. An exact number is what makes this
/// fail when somebody puts a pass back; `lessThan` would let two of the three
/// return unnoticed.
void main() {
  late Directory root;
  late Directory sandbox;
  late Directory music;
  late AppDatabase db;
  late IntakeService service;

  setUp(() {
    root = Directory.systemTemp.createTempSync('musicsync_speed_');
    sandbox = Directory(p.join(root.path, 'library'))..createSync();
    music = Directory(p.join(root.path, 'somewhere'))..createSync();
    db = AppDatabase.openInMemory();
    service = IntakeService(db: db);
  });

  tearDown(() {
    service.dispose();
    db.dispose();
    try {
      root.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold a handle for a moment after the last close.
    }
  });

  /// A song of a given length, distinct from every other unless asked.
  File song(String relative, {int bytes = 4096, int fill = 0}) {
    final file = File(p.join(music.path, relative));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(List<int>.filled(bytes, fill & 0xff));
    return file;
  }

  MusicPlace placeOf(Directory directory) => MusicPlace(
    path: directory.path,
    fileCount: 0,
    totalBytes: 0,
    kind: MusicPlaceKind.chosen,
  );

  List<File> audioIn(Directory directory) => directory
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => p.extension(file.path) == '.mp3')
      .toList();

  Future<IntakeBatch?> run(IntakeMode mode) => service.start(
    places: [placeOf(music)],
    mode: mode,
    sandboxPath: sandbox.path,
  );

  group('what a run costs', () {
    test('a copy reads each file exactly once', () async {
      for (var i = 0; i < 5; i++) {
        song('song $i.mp3', bytes: 4096 + i, fill: i);
      }

      final batch = await run(IntakeMode.copy);

      expect(batch!.doneFiles, 5);
      // One pass per file, and it is the copy itself. The hash comes off the
      // bytes on their way past, so naming the file costs nothing extra; and a
      // copy deletes no original, so there is nothing that a read-back would be
      // protecting. This used to be 15.
      expect(service.wholeFileReads, 5);
    });

    test('a move within one drive reads nothing at all', () async {
      for (var i = 0; i < 5; i++) {
        song('song $i.mp3', bytes: 4096 + i, fill: i);
      }

      final batch = await run(IntakeMode.move);

      expect(batch!.doneFiles, 5);
      // The claim the consent screen makes, kept literally. A move on one drive
      // is a rename, and a rename does not need to know what is inside the
      // file — the only thing that ever did was the duplicate check, and an
      // empty library cannot hold a duplicate of anything.
      //
      // This was 5 before: not a byte was copied, and every byte was read.
      expect(service.wholeFileReads, 0);
      expect(audioIn(music), isEmpty);
      expect(audioIn(sandbox), hasLength(5));
    });

    test('a move that has to cross a drive reads twice, and says why', () async {
      song('travelling.mp3');
      service.alwaysTransferBytes = true;

      await run(IntakeMode.move);

      // Once through on the way over, once back off the disk to check what
      // arrived. The second read is the one a move cannot give up: it is about
      // to delete the only other copy, so what was *sent* is not good enough.
      expect(service.wholeFileReads, 2);
    });

    test(
      'a library it has already seen is not re-read to find that out',
      () async {
        // Music already in the sandbox, of lengths nothing arriving shares.
        for (var i = 0; i < 4; i++) {
          File(p.join(sandbox.path, 'Held', 'held $i.mp3'))
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(List<int>.filled(9000 + i, 7));
        }
        song('new.mp3', bytes: 4096);

        await run(IntakeMode.copy);

        // The old index hashed every file in the sandbox before a byte moved, so
        // bringing one song in to a 40 GB library began by reading all 40 GB.
        // Identical bytes have identical lengths, so a `stat` rules each of those
        // four out, and the only read is the one that does the work.
        expect(service.wholeFileReads, 1);
      },
    );
  });

  group('and it still gets the answers right', () {
    test('a duplicate is found, and costs the two reads it has to', () async {
      final original = song('elsewhere.mp3', bytes: 512, fill: 3);
      File(p.join(sandbox.path, 'Someone', 'Album', '01 Tune.mp3'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(List<int>.filled(512, 3));

      final batch = await run(IntakeMode.move);

      expect(batch!.duplicateFiles, 1);
      expect(batch.doneFiles, 0);
      // The original is untouched, which is the rule that matters most here.
      expect(original.existsSync(), isTrue);
      // The length matched, so both files genuinely had to be read to tell
      // whether they were the same song. Neither is read twice.
      expect(service.wholeFileReads, 2);
    });

    test(
      'two different songs of exactly the same length are both kept',
      () async {
        // The case that would break a size check used as an answer rather than
        // as a filter. Same length, different bytes, and they must not collapse
        // into one another.
        File(p.join(sandbox.path, 'Held', 'held.mp3'))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(List<int>.filled(2048, 1));
        final incoming = song('different.mp3', bytes: 2048, fill: 2);

        final batch = await run(IntakeMode.copy);

        expect(batch!.doneFiles, 1);
        expect(batch.duplicateFiles, 0);
        expect(audioIn(sandbox), hasLength(2));
        expect(incoming.existsSync(), isTrue);
      },
    );

    test('the hash it writes down is the hash of the file that landed', () async {
      // The copy computes this from the bytes as they go past rather than from
      // a pass of its own, and everything downstream trusts it — the scanner
      // takes it as a hint and skips reading the file, and the phone decides
      // from it whether it already has the song. A hash that did not match what
      // is on the disk would be worse than no hash at all.
      song('one.mp3', bytes: 5000, fill: 9);

      final batch = await run(IntakeMode.copy);
      final row = db.intakeFiles(batch!.id).single;

      expect(row.outcome, IntakeOutcome.done);
      expect(row.hash, isNotNull);
      expect(row.hash, await hashFile(File(row.destPath!)));
    });

    test('a copy truncated on the way down is caught by its length', () async {
      // A copy does not read back what it wrote, so this is what stands in its
      // place: the failure that actually happens on a disk that fills up or a
      // share that drops is a short file, and a short file cannot get past a
      // length check.
      final original = song('fragile.mp3', bytes: 4096, fill: 4);
      service.afterCopy = (landed) =>
          landed.writeAsBytesSync(utf8.encode('cut short'));

      final batch = await run(IntakeMode.copy);

      expect(batch!.failedFiles, 1);
      expect(batch.doneFiles, 0);
      expect(original.existsSync(), isTrue);
      expect(audioIn(sandbox), isEmpty);
    });

    test('a second run does not bring the same music in again', () async {
      for (var i = 0; i < 3; i++) {
        song('song $i.mp3', bytes: 4096 + i, fill: i);
      }

      final first = await run(IntakeMode.copy);
      expect(first!.doneFiles, 3);

      // Every one of them is now a known source, so the walk leaves them out
      // before anything is read — the cheapest possible way to answer this,
      // and the reason a re-run costs nothing rather than a re-hash.
      final second = await run(IntakeMode.copy);
      expect(second, isNull);
      expect(service.wholeFileReads, 0);
      expect(audioIn(sandbox), hasLength(3));
    });
  });

  group('a run that died is still picked up', () {
    test('a claim with no hash on it is made good rather than mourned', () async {
      // What a same-drive move leaves behind. It never reads the file, so the
      // claim it stakes carries a destination and nothing else — and a resume
      // that insisted on a hash would find the source gone, find no hash to
      // check the landed file with, and report a file that is sitting safely in
      // the library as a provable loss.
      final only = song('only.mp3', bytes: 3000, fill: 5);
      final size = only.lengthSync();

      db.beginIntake(
        batch: 'interrupted',
        mode: IntakeMode.move,
        roots: [music.path],
        files: [(path: only.path, size: size)],
      );
      final row = db.pendingIntakeFiles('interrupted').single;

      final dest = File(p.join(sandbox.path, 'A Band', 'A Record', '01 A.mp3'))
        ..parent.createSync(recursive: true);
      db.claimIntakeFile(row.id, destPath: dest.path);
      only.renameSync(dest.path);

      await service.resume('interrupted', sandboxPath: sandbox.path);

      final settled = db.intakeFiles('interrupted').single;
      expect(settled.outcome, IntakeOutcome.done);
      expect(settled.destPath, dest.path);
      expect(dest.lengthSync(), size);
      expect(db.intakeBatch('interrupted')!.canUndo, isTrue);
    });

    test(
      'a claim with no hash and nothing at the end of it is still a loss',
      () async {
        // The other half, and the one that must not become forgiving. The claim
        // was staked, the file left its source, and nothing arrived — no length
        // to match, because there is no file to measure.
        final only = song('only.mp3', bytes: 3000, fill: 5);

        db.beginIntake(
          batch: 'interrupted',
          mode: IntakeMode.move,
          roots: [music.path],
          files: [(path: only.path, size: only.lengthSync())],
        );
        db.claimIntakeFile(
          db.pendingIntakeFiles('interrupted').single.id,
          destPath: p.join(sandbox.path, 'A Band', 'A Record', '01 A.mp3'),
        );
        only.deleteSync();

        await service.resume('interrupted', sandboxPath: sandbox.path);

        final settled = db.intakeFiles('interrupted').single;
        expect(settled.outcome, IntakeOutcome.failed);
        expect(settled.detail, contains('did not finish'));
      },
    );

    test(
      'a stump of the wrong length is cleared rather than adopted',
      () async {
        // A hashless claim with a file at the end of it that is not the right
        // size is not this row's work, whatever it is. It goes, and the row is
        // done properly.
        final only = song('only.mp3', bytes: 3000, fill: 5);

        db.beginIntake(
          batch: 'interrupted',
          mode: IntakeMode.copy,
          roots: [music.path],
          files: [(path: only.path, size: only.lengthSync())],
        );
        final dest =
            File(p.join(sandbox.path, 'A Band', 'A Record', '01 A.mp3'))
              ..parent.createSync(recursive: true)
              ..writeAsBytesSync(List<int>.filled(11, 5));
        db.claimIntakeFile(
          db.pendingIntakeFiles('interrupted').single.id,
          destPath: dest.path,
        );

        await service.resume('interrupted', sandboxPath: sandbox.path);

        final landed = audioIn(sandbox).single;
        expect(landed.lengthSync(), 3000);
        expect(p.basename(landed.path), isNot(contains('(2)')));
        expect(
          db.intakeFiles('interrupted').single.outcome,
          IntakeOutcome.done,
        );
      },
    );
  });
}
