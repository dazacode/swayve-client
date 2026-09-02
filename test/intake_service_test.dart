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
import 'package:music_sync/desktop/intake/vault_layout.dart';
import 'package:path/path.dart' as p;

/// Intake, run against real directories.
///
/// Everything here is about what is on the disk afterwards, because that is
/// the only claim worth making: an original that survives a duplicate, an
/// original that survives a copy that went wrong, a file that is not moved
/// twice by a run that starts again. A mock filesystem would agree with the
/// implementation about all of it and prove none of it.
void main() {
  late Directory root;
  late Directory sandbox;
  late Directory music;
  late AppDatabase db;
  late IntakeService service;

  setUp(() {
    root = Directory.systemTemp.createTempSync('musicsync_intake_');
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
      // Windows can hold a handle for a moment after the last close; a temp
      // directory left behind is not a failed test.
    }
  });

  File song(String relative, String content) {
    final file = File(p.join(music.path, relative));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(utf8.encode(content));
    return file;
  }

  MusicPlace placeOf(Directory directory) => MusicPlace(
    path: directory.path,
    // Deliberately wrong. The service re-enumerates rather than trusting
    // what the sweep counted, and this is what proves it.
    fileCount: 999,
    totalBytes: 999,
    kind: MusicPlaceKind.chosen,
  );

  List<File> audioIn(Directory directory) => directory
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => p.extension(file.path) == '.mp3')
      .toList();

  List<File> partialsIn(Directory directory) => directory
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => file.path.endsWith('.part'))
      .toList();

  group('planning', () {
    test(
      'counts what is really there, not what the sweep remembered',
      () async {
        song(p.join('Radiohead', 'Kid A', '01 Everything.mp3'), 'one');
        song(p.join('Radiohead', 'Kid A', '02 The National.mp3'), 'two');
        song(p.join('Radiohead', 'Kid A', 'cover.jpg'), 'not music');

        final plan = await service.plan([
          placeOf(music),
        ], sandboxPath: sandbox.path);

        expect(plan.files, 2);
        expect(plan.bytes, 6);
        expect(plan.knownFiles, 0);
        expect(plan.places.single.files, 2);
      },
    );

    test('says whether a move would be a rename or a transfer', () async {
      song('a.mp3', 'a');

      final plan = await service.plan([
        placeOf(music),
      ], sandboxPath: sandbox.path);

      // Same temp directory, so same drive: the whole point of the consent
      // screen is that this case costs nothing to move and everything to copy.
      expect(plan.places.single.sameVolume, isTrue);
      expect(plan.everyPlaceOnSandboxVolume, isTrue);
      expect(plan.moveCostBytes, 0);
      expect(plan.copyCostBytes, plan.bytes);
    });

    test('leaves out what a previous intake already decided about', () async {
      final kept = song('a.mp3', 'a');
      song('b.mp3', 'b');

      db.beginIntake(
        batch: 'earlier',
        mode: IntakeMode.move,
        roots: [music.path],
        files: [(path: kept.path, size: 1)],
      );
      db.settleIntakeFile(
        db.pendingIntakeFiles('earlier').single.id,
        outcome: IntakeOutcome.duplicate,
      );

      final plan = await service.plan([
        placeOf(music),
      ], sandboxPath: sandbox.path);

      expect(plan.files, 1);
      expect(plan.knownFiles, 1);
      expect(plan.knownBytes, 1);
    });

    test('a place already inside the sandbox contributes nothing', () async {
      final inside = Directory(p.join(sandbox.path, 'Ripped'))..createSync();
      File(p.join(inside.path, 'a.mp3')).writeAsBytesSync(utf8.encode('a'));

      final plan = await service.plan([
        placeOf(inside),
      ], sandboxPath: sandbox.path);

      expect(plan.files, 0);
      expect(plan.places.single.insideSandbox, isTrue);
      expect(plan.isEmpty, isTrue);
    });

    test('free space is reported when the system will say', () async {
      song('a.mp3', 'a');
      final plan = await service.plan([
        placeOf(music),
      ], sandboxPath: sandbox.path);

      // Writable is established by writing, so it is never in doubt.
      expect(plan.sandboxWritable, isTrue);

      // Windows is the platform this ships on and `fsutil` is part of it, so
      // there is no excuse for not knowing there. Elsewhere null is a
      // supported answer — it is shown as "unknown" rather than as room to
      // spare — and only the sanity of a number that did arrive is checked.
      if (Platform.isWindows) expect(plan.freeBytes, isNotNull);
      if (plan.freeBytes != null) {
        expect(plan.freeBytes, greaterThan(0));
        expect(plan.room.isMeasured, isTrue);
      }
      expect(plan.copyFits, isTrue);
    });

    test('an unmeasured drive is not the same as one with no room', () {
      const unknown = SandboxRoom(writable: true, freeBytes: null);
      const measured = SandboxRoom(writable: true, freeBytes: 100);
      const refusing = SandboxRoom(writable: false, freeBytes: null);

      // Not knowing how much room there is may not turn a copy into a move.
      expect(unknown.isMeasured, isFalse);
      expect(unknown.roomFor(1 << 40), isTrue);

      expect(measured.roomFor(99), isTrue);
      expect(measured.roomFor(100), isFalse);

      // A folder that cannot be written to is a refusal, not a warning.
      expect(refusing.roomFor(1), isFalse);
    });

    test('a sandbox that cannot be written to says so', () async {
      // A path under a file is the portable way to have a directory that
      // cannot be created — `mkdir` over it fails on every platform, and no
      // permission juggling or elevated test process is required.
      final blocked = File(p.join(root.path, 'not a folder'))
        ..writeAsBytesSync(utf8.encode('in the way'));

      final room = await measureSandboxRoom(p.join(blocked.path, 'library'));

      expect(room.writable, isFalse);
      expect(room.roomFor(1), isFalse);
    });
  });

  group('bringing music in', () {
    test('a move files songs by their tags and empties the source', () async {
      song(p.join('Boards of Canada', 'Geogaddi', '03 Sunshine.mp3'), 'sun');

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch, isNotNull);
      expect(batch!.state, IntakeState.done);
      expect(batch.doneFiles, 1);

      final landed = audioIn(sandbox).single;
      expect(
        p.relative(landed.path, from: sandbox.path),
        p.join('Boards of Canada', 'Geogaddi', '03 Sunshine.mp3'),
      );
      expect(landed.readAsStringSync(), 'sun');
      expect(audioIn(music), isEmpty);
    });

    test('a move within one drive copies no bytes at all', () async {
      song('big.mp3', 'pretend this is forty megabytes');

      // The claim the consent screen makes: a move on one drive is a rename,
      // so it is instant and needs no free space however large the library is.
      // Nothing else here can see the difference, but a copy cannot happen
      // without going past this hook.
      service.afterCopy = (_) => fail('a same-drive move copied bytes');

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch!.doneFiles, 1);
      expect(
        audioIn(sandbox).single.readAsStringSync(),
        'pretend this is forty megabytes',
      );
    });

    test('progress is measured in bytes, not in files', () async {
      song('small.mp3', 'x');
      song('large.mp3', 'y' * 5000);

      var sawFraction = 0.0;
      service.addListener(() {
        sawFraction = service.progress?.fraction ?? sawFraction;
      });

      await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      final progress = service.progress!;
      expect(progress.totalFiles, 2);
      expect(progress.totalBytes, 5001);
      expect(progress.doneBytes, 5001);
      expect(progress.fraction, 1.0);
      expect(sawFraction, 1.0);
    });

    test('a copy leaves every original where it was', () async {
      song('a.mp3', 'a');
      song('b.mp3', 'b');

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      expect(batch!.doneFiles, 2);
      expect(audioIn(music), hasLength(2));
      expect(audioIn(sandbox), hasLength(2));
    });

    test('a duplicate is left exactly where it is, even on a move', () async {
      // The sandbox already holds these bytes under a different name.
      final held = File(p.join(sandbox.path, 'Someone', 'Album', '01 Tune.mp3'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(utf8.encode('the same song'));

      final original = song('elsewhere.mp3', 'the same song');

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch!.duplicateFiles, 1);
      expect(batch.doneFiles, 0);

      // The one claim that matters: nothing was deleted on the user's behalf.
      expect(original.existsSync(), isTrue);
      expect(original.readAsStringSync(), 'the same song');

      final row = db.intakeFiles(batch.id).single;
      expect(row.outcome, IntakeOutcome.duplicate);
      expect(row.detail, held.path);
      expect(audioIn(sandbox), hasLength(1));
    });

    test('two different songs with one name are both kept', () async {
      final first = Directory(p.join(root.path, 'disk one'))..createSync();
      final second = Directory(p.join(root.path, 'disk two'))..createSync();

      final takes = [(first, 'take one'), (second, 'take 2')];
      for (final (place, content) in takes) {
        final file = File(
          p.join(place.path, 'Nina Simone', 'Live', '01 Wild.mp3'),
        );
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(utf8.encode(content));
      }

      final batch = await service.start(
        places: [placeOf(first), placeOf(second)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      expect(batch!.doneFiles, 2);

      final names = audioIn(sandbox).map((f) => p.basename(f.path)).toList()
        ..sort();
      expect(names, ['01 Wild (2).mp3', '01 Wild.mp3']);
    });

    test('a copy that did not survive the trip is not moved', () async {
      final original = song('fragile.mp3', 'the whole song, every byte of it');

      service
        ..alwaysTransferBytes = true
        // What a failing disk or a full volume looks like from here: the bytes
        // are down, and they are not the right bytes.
        ..afterCopy = (landed) =>
            landed.writeAsBytesSync(utf8.encode('the wh'));

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch!.failedFiles, 1);
      expect(batch.doneFiles, 0);

      // The original is the only copy there is, and it is still here.
      expect(original.existsSync(), isTrue);
      expect(original.readAsStringSync(), 'the whole song, every byte of it');

      expect(audioIn(sandbox), isEmpty);
      expect(partialsIn(sandbox), isEmpty);

      final row = db.intakeFiles(batch.id).single;
      expect(row.outcome, IntakeOutcome.failed);
      expect(row.detail, contains('did not match'));
    });

    test('a rename that refuses falls back to a verified copy', () async {
      final original = song('junction.mp3', 'on a mounted folder');

      // A drive letter is not a volume: a junction or a `subst` path shares
      // its root with the sandbox and is a different filesystem underneath, so
      // the rename is attempted and fails. This is the path a real machine
      // takes, and the one place where getting it wrong deletes an original
      // that never arrived.
      service.refuseRenames = true;

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch!.doneFiles, 1);
      expect(audioIn(sandbox).single.readAsStringSync(), 'on a mounted folder');
      expect(original.existsSync(), isFalse);
      expect(partialsIn(sandbox), isEmpty);
    });

    test('the fallback verifies before it releases the original', () async {
      final original = song('junction.mp3', 'on a mounted folder');

      service
        ..refuseRenames = true
        ..afterCopy = (landed) => landed.writeAsBytesSync(utf8.encode('on a'));

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch!.failedFiles, 1);
      expect(original.readAsStringSync(), 'on a mounted folder');
      expect(audioIn(sandbox), isEmpty);
      expect(partialsIn(sandbox), isEmpty);
    });

    test('a verified copy releases the original', () async {
      final original = song('travelling.mp3', 'across a drive boundary');
      service.alwaysTransferBytes = true;

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch!.doneFiles, 1);
      expect(original.existsSync(), isFalse);
      expect(
        audioIn(sandbox).single.readAsStringSync(),
        'across a drive boundary',
      );
      expect(partialsIn(sandbox), isEmpty);
    });

    test('stopping leaves no half-written file and no waiting rows', () async {
      for (var i = 0; i < 6; i++) {
        song('song $i.mp3', 'the contents of song number $i');
      }

      service
        ..alwaysTransferBytes = true
        ..afterCopy = (_) => service.cancel();

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch!.state, IntakeState.cancelled);
      expect(db.pendingIntakeFiles(batch.id), isEmpty);

      final rows = db.intakeFiles(batch.id);
      expect(rows.every((row) => row.outcome.isSettled), isTrue);
      expect(
        rows.where((row) => row.outcome == IntakeOutcome.skipped),
        isNotEmpty,
      );

      expect(partialsIn(sandbox), isEmpty);
      expect(audioIn(sandbox), hasLength(batch.doneFiles));

      // Nothing was lost in the middle: every file is in exactly one place.
      expect(audioIn(music).length + audioIn(sandbox).length, 6);
    });

    test('a stopped batch can still be undone', () async {
      for (var i = 0; i < 4; i++) {
        song('song $i.mp3', 'contents $i');
      }
      service
        ..alwaysTransferBytes = true
        ..afterCopy = (_) => service.cancel();

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      expect(batch!.canUndo, isTrue);
      expect(await service.undo(batch.id), batch.doneFiles);
      expect(audioIn(music), hasLength(4));
    });
  });

  group('resuming a run that died', () {
    test('a file the dead run already moved is not moved again', () async {
      final first = song('first.mp3', 'first song');
      final second = song('second.mp3', 'second song');

      db.beginIntake(
        batch: 'interrupted',
        mode: IntakeMode.move,
        roots: [music.path],
        files: [
          (path: first.path, size: first.lengthSync()),
          (path: second.path, size: second.lengthSync()),
        ],
      );

      // What a crash between the rename and the row update leaves behind: the
      // file is in the sandbox, the row still says pending, and nothing on
      // disk connects the two.
      final alreadyLanded = File(
        p.join(sandbox.path, 'Unknown Artist', 'Unknown Album', 'first.mp3'),
      )..parent.createSync(recursive: true);
      first.renameSync(alreadyLanded.path);

      await service.resume('interrupted', sandboxPath: sandbox.path);

      expect(alreadyLanded.readAsStringSync(), 'first song');
      expect(audioIn(sandbox), hasLength(2));
      expect(second.existsSync(), isFalse);

      final batch = db.intakeBatch('interrupted')!;
      expect(batch.state, IntakeState.done);
      expect(db.pendingIntakeFiles('interrupted'), isEmpty);

      final vanished = db
          .intakeFiles('interrupted')
          .firstWhere((row) => row.sourcePath == first.path);
      expect(vanished.outcome, IntakeOutcome.failed);
      expect(vanished.detail, contains('interrupted run'));
    });

    test(
      'a claimed move that finished is settled, not attempted again',
      () async {
        final only = song('only.mp3', 'a whole song');
        final hash = await hashFile(only);

        db.beginIntake(
          batch: 'interrupted',
          mode: IntakeMode.move,
          roots: [music.path],
          files: [(path: only.path, size: only.lengthSync())],
        );
        final row = db.pendingIntakeFiles('interrupted').single;

        // Exactly what a run does before it touches anything, and then the
        // rename itself — with the machine dying in the gap before the settle.
        final dest = File(
          p.join(sandbox.path, 'A Band', 'A Record', '01 A.mp3'),
        )..parent.createSync(recursive: true);
        db.claimIntakeFile(row.id, destPath: dest.path, hash: hash);
        only.renameSync(dest.path);

        await service.resume('interrupted', sandboxPath: sandbox.path);

        final settled = db.intakeFiles('interrupted').single;
        expect(settled.outcome, IntakeOutcome.done);
        expect(settled.destPath, dest.path);
        expect(settled.hash, hash);

        expect(dest.readAsStringSync(), 'a whole song');
        expect(audioIn(sandbox), hasLength(1));
        expect(db.intakeBatch('interrupted')!.canUndo, isTrue);
      },
    );

    test('a claimed move that did not finish is a provable failure', () async {
      final only = song('only.mp3', 'a whole song');
      final hash = await hashFile(only);

      db.beginIntake(
        batch: 'interrupted',
        mode: IntakeMode.move,
        roots: [music.path],
        files: [(path: only.path, size: only.lengthSync())],
      );
      final row = db.pendingIntakeFiles('interrupted').single;
      db.claimIntakeFile(
        row.id,
        destPath: p.join(sandbox.path, 'A Band', 'A Record', '01 A.mp3'),
        hash: hash,
      );

      // The claim was staked, the file left its source, and nothing arrived.
      only.deleteSync();

      await service.resume('interrupted', sandboxPath: sandbox.path);

      final settled = db.intakeFiles('interrupted').single;
      expect(settled.outcome, IntakeOutcome.failed);
      expect(settled.detail, contains('did not finish'));
      expect(settled.detail, isNot(contains('may already')));
      expect(audioIn(sandbox), isEmpty);
    });

    test('a partial file at a claimed destination is cleared away', () async {
      final only = song('only.mp3', 'a whole song');
      final hash = await hashFile(only);

      db.beginIntake(
        batch: 'interrupted',
        mode: IntakeMode.copy,
        roots: [music.path],
        files: [(path: only.path, size: only.lengthSync())],
      );
      final row = db.pendingIntakeFiles('interrupted').single;

      final dest = File(p.join(sandbox.path, 'A Band', 'A Record', '01 A.mp3'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(utf8.encode('a whol'));
      db.claimIntakeFile(row.id, destPath: dest.path, hash: hash);

      await service.resume('interrupted', sandboxPath: sandbox.path);

      // The stump is gone rather than left to be filed as a second version of
      // the song, and the copy ran properly this time.
      final landed = audioIn(sandbox).single;
      expect(landed.readAsStringSync(), 'a whole song');
      expect(p.basename(landed.path), isNot(contains('(2)')));
      expect(db.intakeFiles('interrupted').single.outcome, IntakeOutcome.done);
      expect(only.existsSync(), isTrue);
    });

    test('a claim is staked before a file is touched', () async {
      song('only.mp3', 'a whole song');

      String? claimedWhileWorking;
      service
        ..alwaysTransferBytes = true
        ..afterCopy = (_) {
          // Mid-transfer: the row is still pending, and it already says where
          // the bytes are going and what they should weigh.
          final row = db.intakeFiles(service.progress!.batch).single;
          expect(row.outcome, IntakeOutcome.pending);
          expect(row.hash, isNotNull);
          claimedWhileWorking = row.destPath;
        };

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      expect(claimedWhileWorking, isNotNull);
      expect(db.intakeFiles(batch!.id).single.destPath, claimedWhileWorking);
    });

    test('a copy that already landed is recognised as a duplicate', () async {
      final only = song('only.mp3', 'already here');

      db.beginIntake(
        batch: 'interrupted',
        mode: IntakeMode.copy,
        roots: [music.path],
        files: [(path: only.path, size: only.lengthSync())],
      );

      File(p.join(sandbox.path, 'Unknown Artist', 'Unknown Album', 'only.mp3'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(utf8.encode('already here'));

      await service.resume('interrupted', sandboxPath: sandbox.path);

      expect(audioIn(sandbox), hasLength(1));
      expect(only.existsSync(), isTrue);
      expect(
        db.intakeFiles('interrupted').single.outcome,
        IntakeOutcome.duplicate,
      );
    });

    test('a half-written copy left behind is swept up', () async {
      final only = song('only.mp3', 'a song');
      final rubbish = File(p.join(sandbox.path, '~4321_0.part'))
        ..writeAsBytesSync(utf8.encode('half a song'));

      await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      expect(rubbish.existsSync(), isFalse);
      expect(only.existsSync(), isTrue);
    });
  });

  group('undo', () {
    test('puts a move back exactly where it came from', () async {
      final one = song(p.join('Portishead', 'Dummy', '01 Mysterons.mp3'), 'x');
      final two = song(p.join('Portishead', 'Dummy', '02 Sour Times.mp3'), 'y');

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );
      expect(batch!.doneFiles, 2);
      expect(one.existsSync(), isFalse);

      expect(await service.undo(batch.id), 2);

      expect(one.readAsStringSync(), 'x');
      expect(two.readAsStringSync(), 'y');
      expect(audioIn(sandbox), isEmpty);

      final after = db.intakeBatch(batch.id)!;
      expect(after.state, IntakeState.undone);
      expect(after.canUndo, isFalse);

      // The files are back where they started, so a later sweep has to be
      // willing to offer them again.
      expect(db.knownIntakeSources(), isEmpty);
    });

    test('clears the folders it emptied, and nothing else', () async {
      song(p.join('Portishead', 'Dummy', '01 Mysterons.mp3'), 'x');

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );
      await service.undo(batch!.id);

      expect(
        Directory(p.join(sandbox.path, 'Portishead')).existsSync(),
        isFalse,
      );
      expect(sandbox.existsSync(), isTrue);
    });

    test('refuses a copy, which has nothing to put back', () async {
      song('a.mp3', 'a');
      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.copy,
        sandboxPath: sandbox.path,
      );

      expect(batch!.canUndo, isFalse);
      expect(() => service.undo(batch.id), throwsA(isA<IntakeException>()));
      expect(audioIn(sandbox), hasLength(1));
    });

    test('will not put a file back on top of one that never left', () async {
      final original = song('a.mp3', 'a');

      final batch = await service.start(
        places: [placeOf(music)],
        mode: IntakeMode.move,
        sandboxPath: sandbox.path,
      );

      // Something else put a file back at the source in the meantime.
      original.writeAsBytesSync(utf8.encode('something else entirely'));

      expect(await service.undo(batch!.id), 0);
      expect(original.readAsStringSync(), 'something else entirely');
      expect(audioIn(sandbox), hasLength(1));
    });
  });

  group('names Windows will keep', () {
    String under(
      String artist,
      String album,
      String title, {
      int? track,
      int? disc,
      String extension = '.mp3',
    }) => vaultPath(
      sandboxPath: r'C:\Library',
      artist: artist,
      album: album,
      title: title,
      trackNumber: track,
      discNumber: disc,
      extension: extension,
    );

    test('the ordinary case is the obvious one', () {
      expect(
        under('Aphex Twin', 'Selected Ambient Works', 'Xtal', track: 1),
        p.join(
          r'C:\Library',
          'Aphex Twin',
          'Selected Ambient Works',
          '01 Xtal.mp3',
        ),
      );
    });

    test('a second disc keeps its own numbering apart', () {
      expect(
        p.basename(under('A', 'B', 'Reprise', track: 7, disc: 2)),
        '2-07 Reprise.mp3',
      );
      expect(
        p.basename(under('A', 'B', 'Reprise', track: 7, disc: 1)),
        '07 Reprise.mp3',
      );
    });

    test('no illegal character survives', () {
      final path = under(
        'AC/DC',
        'Live: 1980?',
        'Who Made Who <demo>|',
        track: 3,
      );
      final relative = p.relative(path, from: r'C:\Library');

      expect(relative, isNot(contains(':')));
      expect(relative, isNot(contains('?')));
      expect(relative, isNot(contains('<')));
      expect(relative, isNot(contains('|')));
      expect(p.split(relative).first, 'AC DC');
      expect(p.basename(path), '03 Who Made Who demo.mp3');
    });

    test('control characters are taken out', () {
      final path = under('Some\u0000one', 'Al\u0007bum', 'Ti\rtle');
      expect(path, isNot(contains('\u0000')));
      expect(path, isNot(contains('\r')));
      expect(p.basename(path), 'Ti tle.mp3');
    });

    test('device names are escaped, stem and all', () {
      expect(p.basename(under('A', 'B', 'NUL')), 'NUL_.mp3');
      expect(p.basename(under('A', 'B', 'con.live')), 'con_.live.mp3');
      expect(
        p
            .split(p.relative(under('PRN', 'COM1', 'x'), from: r'C:\Library'))
            .take(2),
        ['PRN_', 'COM1_'],
      );
      expect(p.basename(under('A', 'B', 'nothing')), 'nothing.mp3');
    });

    test(
      'trailing dots and spaces are removed, because Windows removes them',
      () {
        // `Album.` and `Album ` are both stored as `Album`, so two folders that
        // were meant to be different silently become one.
        expect(
          p
              .split(
                p.relative(
                  under('Artist ', 'Album.', 'x'),
                  from: r'C:\Library',
                ),
              )
              .take(2),
          ['Artist', 'Album'],
        );
        expect(p.basename(under('A', 'B', 'Fade Out...')), 'Fade Out.mp3');
      },
    );

    test('an empty tag becomes a name people can find again', () {
      final path = under('', '   ', '');
      expect(
        path,
        p.join(
          r'C:\Library',
          unknownArtist,
          unknownAlbum,
          '$untitledTrack.mp3',
        ),
      );
    });

    test('a path too long is shortened rather than refused', () {
      final path = under('A' * 300, 'B' * 300, 'C' * 300, track: 4);

      expect(path.length, lessThanOrEqualTo(maxPathLength));
      expect(p.extension(path), '.mp3');
      for (final part in p.split(p.relative(path, from: r'C:\Library'))) {
        expect(part.length, greaterThan(8));
        expect(part.length, lessThanOrEqualTo(255));
      }
    });

    test('a disambiguated name stays inside the limit too', () {
      final path = withCopySuffix(under('A' * 300, 'B' * 300, 'C' * 300), 12);
      expect(path.length, lessThanOrEqualTo(maxPathLength));
      expect(path, endsWith(' (12).mp3'));
    });

    test('the extension is normalised, never trusted', () {
      expect(p.basename(under('A', 'B', 'x', extension: '.MP3')), 'x.mp3');
      expect(p.basename(under('A', 'B', 'x', extension: 'flac')), 'x.flac');
      expect(p.basename(under('A', 'B', 'x', extension: '')), 'x');
    });
  });
}
