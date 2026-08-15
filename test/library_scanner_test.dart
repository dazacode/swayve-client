import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/desktop/scanner/library_scanner.dart';
import 'package:path/path.dart' as p;

/// The scanner reads a library across several isolates at once. These cover the
/// things that sharding can quietly get wrong: a file handled twice, a file
/// handled by nobody, or identity that fails to survive the trip home.
void main() {
  late Directory sandbox;
  late Directory music;
  late Directory artwork;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('musicsync_scan_');
    music = Directory(p.join(sandbox.path, 'music'))..createSync();
    artwork = Directory(p.join(sandbox.path, 'artwork'))..createSync();
  });

  tearDown(() => sandbox.deleteSync(recursive: true));

  /// Writes a file of [bytes] bytes whose content is unique to [name].
  File seed(String relativePath, {int bytes = 512}) {
    final file = File(p.join(music.path, relativePath));
    file.parent.createSync(recursive: true);
    final seedByte = relativePath.hashCode & 0xff;
    file.writeAsBytesSync(List<int>.filled(bytes, seedByte));
    return file;
  }

  Future<ScanResult> scan({
    Map<String, KnownFile> known = const {},
    Map<String, String> idByHash = const {},
    Map<String, HashHint> hashHints = const {},
    int? workers,
  }) {
    return LibraryScanner(maxWorkers: workers).scan(
      folderPath: music.path,
      artworkDirPath: artwork.path,
      knownByPath: known,
      idByHash: idByHash,
      hashHints: hashHints,
    );
  }

  /// Rebuilds the "what the database already knows" map from a scan's output,
  /// which is what the controller does between runs.
  Map<String, KnownFile> knownFrom(ScanResult result) => {
        for (final track in result.upserts)
          track.sourcePath!: (
            id: track.id,
            size: track.fileSize,
            modifiedMs: track.lastModified.millisecondsSinceEpoch,
            hash: track.hash,
            hasSpec: true,
          ),
      };

  test('every file is imported exactly once, however the work is split',
      () async {
    // Deliberately uneven sizes: the shards are balanced by bytes, so equal
    // files would not exercise the balancing at all.
    for (var i = 0; i < 60; i++) {
      seed(
        'Artist ${i % 7}/Album ${i % 3}/track $i.mp3',
        bytes: 128 + (i * 97) % 4096,
      );
    }

    for (final workers in [1, 3, 16]) {
      final result = await scan(workers: workers);

      expect(result.upserts, hasLength(60), reason: 'workers=$workers');
      expect(result.seenPaths, hasLength(60), reason: 'workers=$workers');
      expect(result.issues, isEmpty, reason: 'workers=$workers');

      final paths = result.upserts.map((t) => t.sourcePath).toSet();
      expect(paths, hasLength(60), reason: 'a shard handled a file twice');

      final ids = result.upserts.map((t) => t.id).toSet();
      expect(ids, hasLength(60), reason: 'two files were minted the same id');
      expect(ids, everyElement(isNotEmpty), reason: 'placeholder id escaped');
    }
  });

  test('the same bytes hash the same whichever worker reads them', () async {
    seed('a/one.mp3');
    seed('b/two.mp3');

    final single = await scan(workers: 1);
    final many = await scan(workers: 8);

    Map<String, String> hashByPath(ScanResult r) =>
        {for (final t in r.upserts) p.basename(t.sourcePath!): t.hash};

    expect(hashByPath(many), equals(hashByPath(single)));
  });

  test('a rescan with nothing changed re-reads nothing', () async {
    for (var i = 0; i < 20; i++) {
      seed('track $i.mp3');
    }

    final first = await scan();
    expect(first.upserts, hasLength(20));

    final second = await scan(known: knownFrom(first));

    expect(second.upserts, isEmpty);
    expect(second.unchanged, 20);
    expect(second.seenPaths, hasLength(20));
    expect(second.hasChanges, isFalse);
  });

  test('a renamed file keeps its id rather than arriving as a new track',
      () async {
    final original = seed('before.mp3');
    final first = await scan();
    final id = first.upserts.single.id;
    final hash = first.upserts.single.hash;

    original.renameSync(p.join(music.path, 'after.mp3'));

    final second = await scan(
      known: knownFrom(first),
      idByHash: {hash: id},
    );

    expect(second.upserts, hasLength(1));
    expect(second.upserts.single.id, id, reason: 'identity did not survive');
    expect(second.upserts.single.sourcePath, endsWith('after.mp3'));
    expect(second.seenPaths.single, endsWith('after.mp3'));
  });

  test('an empty file is reported and left out of the library', () async {
    seed('good.mp3');
    seed('empty.mp3', bytes: 0);

    final result = await scan();

    expect(result.upserts, hasLength(1));
    expect(result.upserts.single.sourcePath, endsWith('good.mp3'));
    expect(result.issues, hasLength(1));
    expect(result.issues.single.path, endsWith('empty.mp3'));
    // Left out of seenPaths so the caller prunes any row still pointing at it.
    expect(result.seenPaths, hasLength(1));
  });

  test('files that are not audio, and dotfiles, are ignored', () async {
    seed('song.mp3');
    seed('cover.jpg');
    seed('notes.txt');
    seed('.hidden.mp3');

    final result = await scan();

    expect(result.upserts, hasLength(1));
    expect(result.upserts.single.sourcePath, endsWith('song.mp3'));
  });

  test('a missing music folder fails loudly instead of reporting an empty '
      'library', () async {
    music.deleteSync(recursive: true);

    await expectLater(scan(), throwsA(isA<FileSystemException>()));
  });

  test('nested folders are walked to the bottom', () async {
    seed('one/two/three/four/deep.mp3');

    final result = await scan();

    expect(result.upserts, hasLength(1));
    expect(result.upserts.single.sourcePath, endsWith('deep.mp3'));
  });

  /// Intake has already hashed everything it moved into the sandbox. Without
  /// these, the scan that follows reads every byte again to learn what is
  /// already written down — which on a real library is the single largest
  /// cost in first-time setup.
  group('hashes measured elsewhere', () {
    /// The paths a scan actually reports, mapped to the hashes it computed.
    ///
    /// Keyed off the scan's own output rather than off what `seed` returned:
    /// `p.join` leaves the forward slash in `'album/song.mp3'` alone, so a key
    /// built from it would never match the back-slashed path the walk yields
    /// on Windows — and the hint would be silently ignored, which is exactly
    /// the failure these tests exist to catch.
    Future<Map<String, String>> hashesByPath() async => {
          for (final track in (await scan()).upserts)
            track.sourcePath!: track.hash,
        };

    Map<String, HashHint> hintsFrom(Map<String, String> hashes) => {
          for (final entry in hashes.entries)
            entry.key: (size: File(entry.key).lengthSync(), hash: entry.value),
        };

    test('a hint is used instead of re-reading the file', () async {
      seed('album/song.mp3');
      final truth = await hashesByPath();

      final result = await scan(hashHints: hintsFrom(truth));

      expect(result.upserts.single.hash, truth.values.single);
    });

    test('a hint whose size no longer matches is ignored', () async {
      // The staleness test, and the reason it carries a size rather than only
      // a path. A wrong hash here would be quietly catastrophic: hashes key
      // the corrections and likes overlays, so the song would arrive wearing
      // somebody else's edits and hearts.
      seed('album/song.mp3', bytes: 512);
      final truth = await hashesByPath();

      final result = await scan(
        hashHints: {
          truth.keys.single: (size: 999999, hash: 'not-this-file'),
        },
      );

      expect(result.upserts.single.hash, truth.values.single);
    });

    test('files with no hint are read as normal', () async {
      seed('album/one.mp3');
      seed('album/two.mp3');
      final truth = await hashesByPath();
      final onlyFirst = {truth.keys.first: truth.values.first};

      final result = await scan(hashHints: hintsFrom(onlyFirst));

      expect(result.upserts, hasLength(2));
      for (final track in result.upserts) {
        expect(track.hash, truth[track.sourcePath]);
      }
    });

    test('a hint survives being shipped to any worker', () async {
      for (var i = 0; i < 12; i++) {
        seed('album/song$i.mp3', bytes: 256 + i);
      }
      final truth = await hashesByPath();

      final result = await scan(workers: 4, hashHints: hintsFrom(truth));

      expect(result.upserts, hasLength(12));
      for (final track in result.upserts) {
        expect(track.hash, truth[track.sourcePath]);
      }
    });
  });
}
