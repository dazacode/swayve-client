import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/intake.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/desktop/cleanup/cleanup_service.dart';
import 'package:music_sync/desktop/cleanup/copy_ranking.dart';
import 'package:path/path.dart' as p;

/// Cleanup, over real files in a real folder.
///
/// The parts worth testing here are all parts that can destroy somebody's
/// music: which copy the ranking picks, which titles the normaliser is willing
/// to call the same song, and whether the sandbox boundary actually holds. None
/// of those can be checked against a mock filesystem, because the thing being
/// checked *is* what happens on disk.
void main() {
  late Directory sandbox;
  late Directory outside;
  late CleanupService service;

  /// The reader is answered by the test rather than by the metadata package.
  /// These files are a few kilobytes of one repeated byte, so the real probe
  /// would — correctly — call every one of them broken, and every test about
  /// duplicates would be a test about corrupt files instead.
  CleanupService serviceSaying(bool readable) =>
      CleanupService(sandbox: sandbox, readable: (_) => readable);

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('swayve_sandbox_');
    outside = Directory.systemTemp.createTempSync('swayve_outside_');
    service = serviceSaying(true);
  });

  tearDown(() {
    for (final directory in [sandbox, outside]) {
      try {
        directory.deleteSync(recursive: true);
      } catch (_) {
        // Windows may still hold a handle briefly; these are temp folders.
      }
    }
  });

  File seed(String relative, {int size = 4096, int fill = 7, Directory? root}) {
    final file = File(p.join((root ?? sandbox).path, relative));
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(List<int>.filled(size, fill));
    return file;
  }

  // ------------------------------------------------------------ normalising

  group('deciding that two files are the same recording', () {
    test('case, punctuation and accents are not differences', () {
      expect(normaliseTitle('Café  Del   Mar'), normaliseTitle('cafe del mar'));
      expect(normaliseTitle("Don't Stop"), normaliseTitle('Dont Stop'));
      expect(
        normaliseTitle('Sunday \u2018Best\u2019'),
        normaliseTitle("Sunday 'Best'"),
      );
      expect(normaliseArtist('Beyoncé'), 'beyonce');
      expect(normaliseArtist('Simon & Garfunkel'), 'simon and garfunkel');
      expect(normaliseArtist('Jay-Z'), 'jay z');
    });

    test('a leading article is not a different band', () {
      expect(normaliseArtist('The Beatles'), normaliseArtist('Beatles'));
      expect(normaliseArtist('A Tribe Called Quest'), 'tribe called quest');
      // Stripping everything would leave nothing to match on.
      expect(normaliseArtist('The The'), 'the');
    });

    test('packaging is stripped from the tail of a title', () {
      const bare = 'Paranoid Android';
      for (final decorated in [
        'Paranoid Android (Remastered)',
        'Paranoid Android (Remastered 2011)',
        'Paranoid Android (2011 Digital Remaster)',
        'Paranoid Android [Explicit]',
        'Paranoid Android (Album Version)',
        'Paranoid Android (Deluxe Edition)',
        'Paranoid Android (Remastered) [Explicit]',
      ]) {
        expect(
          normaliseTitle(decorated),
          normaliseTitle(bare),
          reason: decorated,
        );
      }
    });

    test('a different performance is not stripped', () {
      const bare = 'Paranoid Android';
      for (final other in [
        'Paranoid Android (Live)',
        'Paranoid Android (Acoustic)',
        'Paranoid Android (Radio Edit)',
        'Paranoid Android (Demo)',
        'Paranoid Android (Single Version)',
        'Paranoid Android (Nigel Godrich Remix)',
      ]) {
        expect(
          normaliseTitle(other),
          isNot(normaliseTitle(bare)),
          reason: '$other names a different recording',
        );
      }
    });

    test('featured artists are a credit, not part of the song', () {
      expect(
        normaliseTitle('Umbrella (feat. Jay-Z)'),
        normaliseTitle('Umbrella'),
      );
      expect(
        normaliseTitle('Umbrella feat. Jay-Z'),
        normaliseTitle('Umbrella'),
      );
      expect(normaliseTitle('Umbrella ft. JAY Z'), normaliseTitle('Umbrella'));
      expect(normaliseArtist('Rihanna featuring Jay-Z'), 'rihanna');

      // "with" is deliberately left alone: it lives inside band names.
      expect(normaliseArtist('Sleeping With Sirens'), 'sleeping with sirens');
    });

    test('a track number prefix goes, but a number in the title stays', () {
      expect(normaliseTitle('01. Airbag'), normaliseTitle('Airbag'));
      expect(normaliseTitle('7 - Airbag'), normaliseTitle('Airbag'));
      expect(normaliseTitle('03 Airbag'), normaliseTitle('Airbag'));
      expect(normaliseTitle('12) Airbag'), normaliseTitle('Airbag'));

      expect(normaliseTitle('99 Problems'), '99 problems');
      expect(normaliseTitle('7 Nation Army'), '7 nation army');
      expect(normaliseTitle('1979'), '1979');
    });

    test('a key nothing can be told apart by is refused', () {
      expect(const RecordingKey('unknown artist', 'airbag').isUsable, isFalse);
      expect(const RecordingKey('various artists', 'airbag').isUsable, isFalse);
      expect(const RecordingKey('radiohead', 'untitled').isUsable, isFalse);
      expect(const RecordingKey('', 'airbag').isUsable, isFalse);
      expect(const RecordingKey('radiohead', 'airbag').isUsable, isTrue);
    });
  });

  // --------------------------------------------------------------- ranking

  group('choosing which copy to keep', () {
    test('lossless beats lossy, whatever the bitrate says', () {
      final flac = _track(
        id: 'flac',
        hash: 'a',
        path: r'C:\music\a-very-long-name-for-a-file.flac',
        format: 'flac',
        spec: const AudioSpec(
          codec: AudioCodec.flac,
          sampleRate: 44100,
          bitDepth: 16,
          bitrate: 900000,
        ),
      );
      final mp3 = _track(
        id: 'mp3',
        hash: 'b',
        path: r'C:\m\a.mp3',
        spec: const AudioSpec(
          codec: AudioCodec.mp3,
          sampleRate: 44100,
          bitrate: 320000,
        ),
      );

      final ranked = rankCopies([mp3, flac]);
      expect(ranked.keep.id, 'flac');
      expect(ranked.rule, KeepRule.lossless);
      expect(ranked.reason, contains('FLAC'));
    });

    test(
      'a row indexed before the header reader is still known to be lossless',
      () {
        final flac = _track(
          id: 'flac',
          hash: 'a',
          path: r'C:\m\a.flac',
          format: 'flac',
          spec: AudioSpec.unknown,
        );
        final mp3 = _track(id: 'mp3', hash: 'b', path: r'C:\m\a.mp3');

        expect(rankCopies([mp3, flac]).keep.id, 'flac');
      },
    );

    test('between two lossy copies, the higher bitrate wins', () {
      final low = _track(
        id: 'low',
        hash: 'a',
        path: r'C:\m\a.mp3',
        spec: const AudioSpec(
          codec: AudioCodec.mp3,
          sampleRate: 44100,
          bitrate: 128000,
        ),
      );
      final high = _track(
        id: 'high',
        hash: 'b',
        path: r'C:\music\somewhere\deeper\b.mp3',
        spec: const AudioSpec(
          codec: AudioCodec.mp3,
          sampleRate: 44100,
          bitrate: 320000,
        ),
      );

      final ranked = rankCopies([low, high]);
      expect(ranked.keep.id, 'high');
      expect(ranked.rule, KeepRule.bitrate);
      expect(ranked.reason, contains('320 kbps'));
    });

    test('a truncated download loses on length', () {
      const spec = AudioSpec(
        codec: AudioCodec.mp3,
        sampleRate: 44100,
        bitrate: 320000,
      );
      final whole = _track(
        id: 'whole',
        hash: 'a',
        path: r'C:\m\aaaaaaaaaaaaaaaaaaaa.mp3',
        spec: spec,
        duration: const Duration(minutes: 6, seconds: 27),
      );
      final cut = _track(
        id: 'cut',
        hash: 'b',
        path: r'C:\m\b.mp3',
        spec: spec,
        duration: const Duration(seconds: 41),
      );

      final ranked = rankCopies([cut, whole]);
      expect(ranked.keep.id, 'whole');
      expect(ranked.rule, KeepRule.duration);
      expect(ranked.reason, contains('cut short'));
    });

    test('identical audio is settled by tags, then by the shortest path', () {
      final bare = _track(id: 'bare', hash: 'a', path: r'C:\m\a.mp3');
      final tagged = _track(
        id: 'tagged',
        hash: 'b',
        path: r'C:\m\a much longer path\b.mp3',
        year: 1997,
        trackNumber: 4,
        artworkPath: r'C:\art\x.img',
      );

      final byTags = rankCopies([bare, tagged]);
      expect(byTags.keep.id, 'tagged');
      expect(byTags.rule, KeepRule.tags);

      final short = _track(id: 'short', hash: 'a', path: r'C:\m\a.mp3');
      final long = _track(
        id: 'long',
        hash: 'b',
        path: r'C:\m\backup of my music\a.mp3',
      );
      final byPath = rankCopies([long, short]);
      expect(byPath.keep.id, 'short');
      expect(byPath.rule, KeepRule.path);
    });

    test('the winner does not depend on the order it was handed in', () {
      final copies = [
        _track(id: 'a', hash: 'a', path: r'C:\m\a.mp3'),
        _track(
          id: 'b',
          hash: 'b',
          path: r'C:\m\b.flac',
          format: 'flac',
          spec: const AudioSpec(codec: AudioCodec.flac, sampleRate: 44100),
        ),
        _track(id: 'c', hash: 'c', path: r'C:\m\c.mp3', year: 2001),
      ];

      expect(rankCopies(copies).keep.id, 'b');
      expect(rankCopies(copies.reversed.toList()).keep.id, 'b');
      expect(rankCopies([copies[2], copies[0], copies[1]]).keep.id, 'b');
    });
  });

  // -------------------------------------------------------------- analysis

  group('planning a cleanup', () {
    test('the same bytes in two folders collapse to one entry', () async {
      final kept = seed(r'Radiohead\OK Computer\Airbag.mp3');
      final stray = seed(r'Old backups\from the laptop\Airbag (copy).mp3');

      final plan = await service.analyse(
        tracks: [
          _track(id: 't1', hash: 'same', path: kept.path, title: 'Airbag'),
          _track(id: 't2', hash: 'same', path: stray.path, title: 'Airbag'),
        ],
        intakeMode: IntakeMode.copy,
      );

      expect(plan.groups, hasLength(1));
      final group = plan.groups.single;
      expect(group.issue, CleanupIssue.exactDuplicate);
      expect(group.keep!.id, 't1');
      expect(group.remove.single.id, 't2');
      expect(plan.entriesRemoved, 1);
      expect(plan.entriesAfter, 1);
      expect(plan.bytesReclaimed, stray.lengthSync());
    });

    test('the FLAC and the MP3 of one song are one near duplicate', () async {
      final flac = seed(r'Radiohead\OK Computer\Airbag.flac', size: 20000);
      final mp3 = seed(r'Downloads\01. Airbag (Remastered).mp3', size: 3000);

      final plan = await service.analyse(
        tracks: [
          _track(
            id: 'flac',
            hash: 'a',
            path: flac.path,
            title: 'Airbag',
            artist: 'Radiohead',
            format: 'flac',
            spec: const AudioSpec(
              codec: AudioCodec.flac,
              sampleRate: 44100,
              bitDepth: 16,
              bitrate: 900000,
            ),
            duration: const Duration(minutes: 4, seconds: 44),
          ),
          _track(
            id: 'mp3',
            hash: 'b',
            path: mp3.path,
            title: '01. Airbag (Remastered)',
            artist: 'radiohead',
            duration: const Duration(minutes: 4, seconds: 45),
          ),
        ],
        intakeMode: IntakeMode.move,
      );

      expect(plan.groups, hasLength(1));
      final group = plan.groups.single;
      expect(group.issue, CleanupIssue.nearDuplicate);
      expect(group.keep!.id, 'flac');
      expect(group.reason, contains('FLAC'));
      expect(plan.bytesReclaimed, mp3.lengthSync());
      expect(
        plan.sandboxHoldsOnlyCopy,
        isTrue,
        reason: 'after a move the sandbox is the only copy',
      );
    });

    test('a longer gap than the tolerance is left alone', () async {
      final one = seed(r'a\Airbag.flac');
      final two = seed(r'b\Airbag.mp3', fill: 9);

      final plan = await service.analyse(
        tracks: [
          _track(
            id: 'one',
            hash: 'a',
            path: one.path,
            title: 'Airbag',
            duration: const Duration(minutes: 4, seconds: 44),
          ),
          _track(
            id: 'two',
            hash: 'b',
            path: two.path,
            title: 'Airbag',
            duration: const Duration(minutes: 4, seconds: 58),
          ),
        ],
        intakeMode: IntakeMode.copy,
      );

      expect(plan.groups, isEmpty);
    });

    test('a live take is never grouped with the studio one', () async {
      final studio = seed(r'a\Airbag.flac');
      final live = seed(r'b\Airbag Live.mp3', fill: 9);

      final plan = await service.analyse(
        tracks: [
          _track(id: 'studio', hash: 'a', path: studio.path, title: 'Airbag'),
          _track(
            id: 'live',
            hash: 'b',
            path: live.path,
            title: 'Airbag (Live)',
          ),
        ],
        intakeMode: IntakeMode.copy,
      );

      expect(plan.groups, isEmpty);
    });

    test('untagged files are not all the same song', () async {
      final one = seed(r'a\1.mp3');
      final two = seed(r'b\2.mp3', fill: 9);

      final plan = await service.analyse(
        tracks: [
          _track(
            id: 'one',
            hash: 'a',
            path: one.path,
            title: 'Unknown Title',
            artist: 'Unknown Artist',
          ),
          _track(
            id: 'two',
            hash: 'b',
            path: two.path,
            title: 'Unknown Title',
            artist: 'Unknown Artist',
          ),
        ],
        intakeMode: IntakeMode.copy,
      );

      expect(plan.groups, isEmpty);
    });

    test(
      'empty, missing, lengthless and unreadable files are all broken',
      () async {
        final empty = seed(r'a\empty.mp3', size: 0);
        final lengthless = seed(r'a\lengthless.mp3');
        final unreadable = seed(r'a\rotten.mp3', fill: 3);
        final missing = p.join(sandbox.path, r'a\gone.mp3');

        final picky = CleanupService(
          sandbox: sandbox,
          readable: (file) => file.path != unreadable.path,
        );

        final plan = await picky.analyse(
          tracks: [
            _track(id: 'empty', hash: 'a', path: empty.path),
            _track(
              id: 'lengthless',
              hash: 'b',
              path: lengthless.path,
              duration: Duration.zero,
            ),
            _track(id: 'rotten', hash: 'c', path: unreadable.path),
            _track(id: 'missing', hash: 'd', path: missing),
          ],
          intakeMode: IntakeMode.copy,
        );

        expect(plan.groups, hasLength(4));
        expect(
          plan.groups.every((g) => g.issue == CleanupIssue.broken),
          isTrue,
        );
        expect(plan.groups.every((g) => g.keep == null), isTrue);
        expect(plan.entriesRemoved, 4);

        String reasonFor(String id) =>
            plan.groups.firstWhere((g) => g.remove.single.id == id).reason;
        expect(reasonFor('empty'), contains('zero bytes'));
        expect(reasonFor('lengthless'), contains('no length'));
        expect(reasonFor('rotten'), contains('read as audio'));
        expect(reasonFor('missing'), contains('no longer on disk'));

        // Only what is really there can be reclaimed.
        expect(
          plan.bytesReclaimed,
          lengthless.lengthSync() + unreadable.lengthSync(),
        );
      },
    );

    test(
      'rows pointing outside the sandbox are counted, never planned',
      () async {
        final inside = seed(r'a\Airbag.mp3');
        final elsewhere = seed('Airbag.mp3', root: outside);

        final plan = await service.analyse(
          tracks: [
            _track(id: 'in', hash: 'same', path: inside.path),
            _track(id: 'out', hash: 'same', path: elsewhere.path),
          ],
          intakeMode: IntakeMode.copy,
        );

        expect(plan.groups, isEmpty, reason: 'one copy is not a duplicate');
        expect(plan.considered, 1);
        expect(plan.outsideSandbox, 1);
        expect(elsewhere.existsSync(), isTrue);
      },
    );

    test(
      'a library read back out of the database plans the same way',
      () async {
        final db = AppDatabase.openInMemory();
        addTearDown(db.dispose);

        final kept = seed(r'Radiohead\Airbag.mp3');
        final stray = seed(r'Downloads\new folder (2)\Airbag.mp3');

        db.upsertTracks([
          _track(id: 't1', hash: 'same', path: kept.path, title: 'Airbag'),
          _track(id: 't2', hash: 'same', path: stray.path, title: 'Airbag'),
        ]);

        final plan = await service.analyse(
          tracks: db.allTracks(),
          intakeMode: IntakeMode.copy,
        );

        expect(plan.entriesRemoved, 1);
        expect(plan.groups.single.keep!.id, 't1');
      },
    );
  });

  // ---------------------------------------------------------- the boundary

  group('the sandbox boundary', () {
    test('only paths beneath the sandbox are inside it', () {
      expect(
        service.isInsideSandbox(p.join(sandbox.path, 'a', 'b.mp3')),
        isTrue,
      );
      expect(service.isInsideSandbox(sandbox.path), isTrue);
      expect(service.isInsideSandbox(p.join(outside.path, 'b.mp3')), isFalse);
      expect(service.isInsideSandbox(''), isFalse);
    });

    test('walking out with .. does not get you out', () {
      final traversal = p.join(
        sandbox.path,
        '..',
        p.basename(outside.path),
        'b.mp3',
      );
      expect(service.isInsideSandbox(traversal), isFalse);

      // And the same path with something really there, so the check is doing
      // more than reading a string that happens to contain "..".
      seed('b.mp3', root: outside);
      expect(service.isInsideSandbox(traversal), isFalse);
      expect(
        service.isInsideSandbox(p.join(sandbox.path, 'x', '..', 'b.mp3')),
        isTrue,
      );
    });

    test(
      'quarantine refuses a plan naming a file outside the sandbox',
      () async {
        final elsewhere = seed('precious.mp3', root: outside);
        final plan = CleanupPlan(
          groups: [
            CleanupGroup(
              issue: CleanupIssue.broken,
              keep: null,
              remove: [_track(id: 'x', hash: 'x', path: elsewhere.path)],
              reason: 'nonsense',
              bytes: 0,
            ),
          ],
          intakeMode: IntakeMode.copy,
          considered: 1,
          outsideSandbox: 0,
        );

        await expectLater(
          service.quarantine(plan),
          throwsA(isA<CleanupException>()),
        );
        expect(elsewhere.existsSync(), isTrue);
      },
    );

    test(
      'quarantine refuses a .. path even though it spells a real file',
      () async {
        final elsewhere = seed('precious.mp3', root: outside);
        final traversal = p.join(
          sandbox.path,
          '..',
          p.basename(outside.path),
          'precious.mp3',
        );

        final plan = CleanupPlan(
          groups: [
            CleanupGroup(
              issue: CleanupIssue.broken,
              keep: null,
              remove: [_track(id: 'x', hash: 'x', path: traversal)],
              reason: 'nonsense',
              bytes: 0,
            ),
          ],
          intakeMode: IntakeMode.copy,
          considered: 1,
          outsideSandbox: 0,
        );

        await expectLater(
          service.quarantine(plan),
          throwsA(isA<CleanupException>()),
        );
        expect(elsewhere.existsSync(), isTrue);
      },
    );
  });

  // --------------------------------------------------------- the quarantine

  group('the quarantine', () {
    const keeperRelative = r'Radiohead\Airbag.mp3';
    const loserRelative = r'Downloads\new folder (2)\Airbag.mp3';

    Track keeperTrack() => _track(
      id: 't1',
      hash: 'same',
      path: p.join(sandbox.path, keeperRelative),
      title: 'Airbag',
    );

    Future<CleanupPlan> planForDuplicate() async {
      seed(keeperRelative);
      seed(loserRelative);
      return service.analyse(
        tracks: [
          keeperTrack(),
          _track(
            id: 't2',
            hash: 'same',
            path: p.join(sandbox.path, loserRelative),
            title: 'Airbag',
          ),
        ],
        intakeMode: IntakeMode.copy,
      );
    }

    test('losers move out of the way and are written down', () async {
      final plan = await planForDuplicate();
      final loser = plan.groups.single.remove.single.sourcePath!;
      final bytes = File(loser).readAsBytesSync();

      final result = await service.quarantine(plan);

      expect(result.failures, isEmpty);
      expect(result.moved, hasLength(1));
      expect(File(loser).existsSync(), isFalse);

      final entry = result.moved.single;
      expect(entry.originalPath, loser);
      expect(File(entry.storedPath).existsSync(), isTrue);
      expect(File(entry.storedPath).readAsBytesSync(), bytes);
      expect(result.bytes, bytes.length);

      // The stored name must not look like music, or the next scan would walk
      // the quarantine and put every one of these back in the library.
      expect(p.extension(entry.storedPath), '.quarantined');
      expect(isSupportedAudioFile(entry.storedPath), isFalse);

      final manifest = await service.readManifest();
      expect(manifest, hasLength(1));
      expect(manifest.single.originalPath, loser);
      expect(manifest.single.trackId, 't2');
      expect(manifest.single.issue, CleanupIssue.exactDuplicate);
    });

    test('restore puts the file back exactly where it was', () async {
      final plan = await planForDuplicate();
      final loser = plan.groups.single.remove.single.sourcePath!;
      final bytes = File(loser).readAsBytesSync();

      await service.quarantine(plan);
      expect(File(loser).existsSync(), isFalse);

      final restored = await service.restore();

      expect(restored.failures, isEmpty);
      expect(restored.restored, hasLength(1));
      expect(File(loser).existsSync(), isTrue);
      expect(File(loser).readAsBytesSync(), bytes);
      expect(await service.readManifest(), isEmpty);
    });

    test('restore never writes over something that came back', () async {
      final plan = await planForDuplicate();
      final loser = plan.groups.single.remove.single.sourcePath!;

      await service.quarantine(plan);
      File(loser).writeAsBytesSync(List<int>.filled(11, 42));

      final restored = await service.restore();

      expect(restored.restored, isEmpty);
      expect(restored.failures, hasLength(1));
      expect(File(loser).readAsBytesSync(), List<int>.filled(11, 42));
      expect(
        await service.readManifest(),
        hasLength(1),
        reason: 'still held, so somebody can decide what to do',
      );
    });

    test('a second quarantine keeps the first one', () async {
      final first = await planForDuplicate();
      await service.quarantine(first);

      const secondLoser = r'Downloads\one more copy\Airbag.mp3';
      seed(secondLoser, fill: 9);
      final second = await service.analyse(
        tracks: [
          keeperTrack(),
          _track(
            id: 't3',
            hash: 'same',
            path: p.join(sandbox.path, secondLoser),
            title: 'Airbag',
          ),
        ],
        intakeMode: IntakeMode.copy,
      );
      await service.quarantine(second);

      final manifest = await service.readManifest();
      expect(manifest, hasLength(2));
      expect(manifest.map((e) => e.id).toSet(), hasLength(2));
      expect(manifest.every((e) => File(e.storedPath).existsSync()), isTrue);
    });

    test('a quarantined file is never proposed for removal again', () async {
      final plan = await planForDuplicate();
      await service.quarantine(plan);

      final again = await service.analyse(
        tracks: [
          keeperTrack(),
          // A stale row still pointing at the quarantined copy.
          _track(
            id: 'q',
            hash: 'same',
            path: (await service.readManifest()).single.storedPath,
            title: 'Airbag',
          ),
        ],
        intakeMode: IntakeMode.copy,
      );

      expect(again.groups, isEmpty);
      expect(again.considered, 1);
    });

    test('empty is final, and reaches nothing but the quarantine', () async {
      final plan = await planForDuplicate();
      final keeper = plan.groups.single.keep!.sourcePath!;
      final loser = plan.groups.single.remove.single.sourcePath!;
      final bystander = seed(r'Other\Not part of this.mp3', size: 512);

      await service.quarantine(plan);
      final held = await service.quarantineSizeBytes();
      expect(held, greaterThan(0));

      final freed = await service.empty();

      expect(freed, held);
      expect(service.quarantineDir.existsSync(), isFalse);
      expect(File(loser).existsSync(), isFalse);
      expect(File(keeper).existsSync(), isTrue);
      expect(bystander.existsSync(), isTrue);
      expect(sandbox.existsSync(), isTrue);

      // Irreversible: there is nothing left to put back, and asking is not an
      // error either.
      expect(await service.readManifest(), isEmpty);
      final restored = await service.restore();
      expect(restored.restored, isEmpty);
      expect(restored.failures, isEmpty);
      expect(File(loser).existsSync(), isFalse);
    });

    test('emptying nothing costs nothing', () async {
      expect(await service.empty(), 0);
      expect(await service.quarantineSizeBytes(), 0);
    });
  });
}

/// A track with everything filled in but the parts a test cares about.
Track _track({
  required String id,
  required String hash,
  required String path,
  String title = 'Song',
  String artist = 'Artist',
  String album = 'Album',
  String format = 'mp3',
  Duration duration = const Duration(minutes: 3, seconds: 30),
  AudioSpec spec = const AudioSpec(
    codec: AudioCodec.mp3,
    sampleRate: 44100,
    bitrate: 192000,
  ),
  int? year,
  int? trackNumber,
  String? artworkPath,
}) => Track(
  id: id,
  hash: hash,
  title: title,
  artist: artist,
  albumArtist: artist,
  album: album,
  duration: duration,
  format: format,
  fileSize: 0,
  dateAdded: DateTime(2026),
  lastModified: DateTime(2026),
  sourcePath: path,
  artworkPath: artworkPath,
  year: year,
  trackNumber: trackNumber,
  syncState: SyncState.downloaded,
  spec: spec,
);
