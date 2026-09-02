import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/track_edit.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/plugins/plugin_manager.dart';
import 'package:music_sync/desktop/metadata/library_health.dart';
import 'package:music_sync/desktop/metadata/metadata_service.dart';
import 'package:music_sync/core/metadata/musicbrainz.dart';
import 'package:music_sync/desktop/metadata/tagging_run.dart';
import 'package:path/path.dart' as p;

/// Working out what a library is missing, and fixing a whole class of it at
/// once.
///
/// Two properties are load-bearing here and both are easy to break without
/// noticing. The first is that the detection rules refuse to condemn a real
/// song: a bulk run acts on whatever these say, so a heuristic that flags
/// `1901` is a heuristic that renames somebody's records. The second is that
/// the runner asks about a *record* rather than a song — at one request per
/// second that is the difference between a minute and a quarter of an hour, and
/// nothing in a passing test would otherwise notice it regressing.
void main() {
  Track scanned(
    String id, {
    required String hash,
    String title = 'Some Song',
    String artist = 'The Band',
    String? albumArtist,
    String album = 'First Album',
    String directory = 'first-album',
    int? trackNumber,
    int? year = 1981,
    String? genre = 'Post-Punk',
    String? artworkPath = '/covers/first.jpg',
  }) {
    return Track(
      id: id,
      hash: hash,
      title: title,
      artist: artist,
      albumArtist: albumArtist ?? artist,
      album: album,
      trackNumber: trackNumber,
      year: year,
      genre: genre,
      artworkPath: artworkPath,
      duration: const Duration(minutes: 4),
      format: 'flac',
      fileSize: 30 * 1024 * 1024,
      sourcePath: p.join('/music', directory, '$id.flac'),
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      syncState: SyncState.downloaded,
      spec: const AudioSpec(codec: AudioCodec.flac, bitDepth: 16),
    );
  }

  group('a title that is really a filename', () {
    void flagged(String title, {int? trackNumber}) {
      expect(
        looksLikeFilename(title, trackNumber: trackNumber),
        isTrue,
        reason: '"$title" is a filename, not a title',
      );
    }

    void spared(String title, {int? trackNumber}) {
      expect(
        looksLikeFilename(title, trackNumber: trackNumber),
        isFalse,
        reason: '"$title" is a real song and must survive a bulk run',
      );
    }

    test('the shapes a ripper leaves behind', () {
      flagged('01_track01');
      flagged('Track 05');
      flagged('track05');
      flagged('audio_1234');
      flagged('01');
      flagged('007');
      flagged('song.mp3');
      flagged('Some Song.flac');
      flagged('03 - Some Song');
      flagged('03 – Some Song');
      flagged('12. Some Song');
      flagged('04_Some_Song');
      flagged('20240117093011');
      flagged('New Recording 3');
      flagged('Untitled 4');
    });

    test('and the real songs it must not touch', () {
      // Every one of these is a released recording. A rule that cannot tell
      // them from an index is a rule that renames them.
      spared('1901');
      spared('1979');
      spared('2112');
      spared('99');
      spared('7');
      spared('99 Problems');
      spared('8 Mile');
      spared('21 Guns');
      spared('50 Ways to Leave Your Lover');
      spared('10,000 Days');
      spared('1-800-273-8255');
      spared('1.21 Gigawatts');
      spared('4 Minutes');
      spared('93 til Infinity');
      spared('So What');
      spared('Blue in Green');
    });

    test('a bare number is condemned only when it repeats the track number', () {
      // `3` alone could be a song. `3` on the third file of a record is what a
      // filename looks like once the extension has been trimmed off it.
      spared('3');
      flagged('3', trackNumber: 3);
      spared('3', trackNumber: 9);
    });

    test('underscores only count when there are no spaces to be had', () {
      flagged('nine_inch_nails_closer');
      expect(
        looksLikeFilename('Say Hello 2 Heaven _ Reach Down'),
        isFalse,
        reason: 'a title with both was typed by somebody, oddly or not',
      );
    });

    test('placeholders count as needing work, filename-shaped or not', () {
      expect(
        titleNeedsWork(scanned('t', hash: 'h', title: 'Unknown Title')),
        isTrue,
      );
      expect(titleNeedsWork(scanned('t', hash: 'h', title: '   ')), isTrue);
      expect(
        titleNeedsWork(scanned('t', hash: 'h', title: 'So What')),
        isFalse,
      );
    });
  });

  group('names that say nothing', () {
    test('the words a tagger writes when it has nothing', () {
      for (final value in [
        '',
        '   ',
        'Unknown',
        'unknown artist',
        'Unknown Album',
        '<unknown>',
        '[Unknown]',
        'N/A',
        'Various Artists',
        'VA',
        '-',
      ]) {
        expect(isPlaceholderName(value), isTrue, reason: '"$value"');
      }
    });

    test('and the bands that merely look like them', () {
      for (final value in [
        'Unknown Mortal Orchestra',
        'The Unknown',
        'Various Production',
        'Nada Surf',
        'Nothing But Thieves',
      ]) {
        expect(isPlaceholderName(value), isFalse, reason: '"$value"');
      }
    });
  });

  group('what a library is missing', () {
    test('each fault lands in its own bucket with the songs it affects', () {
      final tracks = [
        scanned(
          't1',
          hash: 'h1',
          artist: 'Unknown Artist',
          albumArtist: 'The Band',
        ),
        scanned('t2', hash: 'h2', title: '02_track02'),
        scanned('t3', hash: 'h3', artworkPath: null),
        scanned('t4', hash: 'h4', year: null),
        scanned('t5', hash: 'h5', genre: null),
      ];
      final health = analyseLibrary(tracks);

      expect(health.countOf(LibraryIssue.placeholderArtist), 1);
      expect(health.countOf(LibraryIssue.filenameTitle), 1);
      expect(health.countOf(LibraryIssue.noArtwork), 1);
      expect(health.countOf(LibraryIssue.noYear), 1);
      expect(health.countOf(LibraryIssue.noGenre), 1);
      expect(
        health.bucket(LibraryIssue.noYear)!.tracks.single.id,
        't4',
        reason: 'a bucket carries the tracks, not only a number',
      );
      expect(health.affectedCount, 5);
      expect(health.healthyCount, 0);
    });

    test('a clean library reports nothing at all', () {
      final health = analyseLibrary([
        scanned('t1', hash: 'h1', trackNumber: 1),
        scanned('t2', hash: 'h2', trackNumber: 2),
      ]);

      expect(
        health.buckets,
        isEmpty,
        reason:
            'nine headings all reading zero is how a report stops '
            'being read',
      );
      expect(health.healthyCount, 2);
    });

    test('a numberless song alone is fine; a numberless record is not', () {
      final alone = analyseLibrary([
        scanned('t1', hash: 'h1', album: 'Single', directory: 'single'),
      ]);
      expect(alone.countOf(LibraryIssue.noTrackNumber), 0);

      final record = analyseLibrary([
        scanned('t1', hash: 'h1'),
        scanned('t2', hash: 'h2'),
        scanned('t3', hash: 'h3'),
      ]);
      expect(
        record.countOf(LibraryIssue.noTrackNumber),
        3,
        reason: 'this is the record that will play alphabetically',
      );
    });

    test('an album artist is missing only when the songs already answer it', () {
      final obvious = analyseLibrary([
        scanned('t1', hash: 'h1', artist: 'The Band', albumArtist: ''),
        scanned('t2', hash: 'h2', artist: 'The Band', albumArtist: ''),
      ]);
      expect(obvious.countOf(LibraryIssue.missingAlbumArtist), 2);

      // Four different performers on one record is a question, not an omission.
      final compilation = analyseLibrary([
        scanned(
          't1',
          hash: 'h1',
          album: 'Now 42',
          directory: 'now42',
          artist: 'One',
          albumArtist: '',
        ),
        scanned(
          't2',
          hash: 'h2',
          album: 'Now 42',
          directory: 'now42',
          artist: 'Two',
          albumArtist: '',
        ),
      ]);
      expect(compilation.countOf(LibraryIssue.missingAlbumArtist), 0);
    });

    test('"Various Artists" is a shrug on a song and a fact on a record', () {
      final fallback = analyseLibrary([
        scanned(
          't1',
          hash: 'h1',
          artist: 'Various Artists',
          albumArtist: 'Various Artists',
        ),
      ]);
      expect(fallback.countOf(LibraryIssue.placeholderArtist), 1);

      final real = analyseLibrary([
        scanned(
          't1',
          hash: 'h1',
          album: 'Now 42',
          directory: 'now42',
          artist: 'One',
          albumArtist: 'Various Artists',
        ),
        scanned(
          't2',
          hash: 'h2',
          album: 'Now 42',
          directory: 'now42',
          artist: 'Two',
          albumArtist: 'Various Artists',
        ),
      ]);
      expect(
        real.countOf(LibraryIssue.placeholderArtist),
        0,
        reason:
            'the songs name real performers, so the record really is a '
            'compilation',
      );
      final cluster = real.clusters.single;
      expect(cluster.looksLikeCompilation, isTrue);
      expect(cluster.isInconsistent, isFalse);
    });
  });

  group('a record that has come apart', () {
    test('two spellings of one album are one record and one fault', () {
      final health = analyseLibrary([
        scanned('t1', hash: 'h1', album: 'First Album', trackNumber: 1),
        scanned('t2', hash: 'h2', album: 'First Album', trackNumber: 2),
        scanned('t3', hash: 'h3', album: 'Frist Album', trackNumber: 3),
      ]);

      expect(
        health.clusters,
        hasLength(1),
        reason: 'a typo does not make it a different record',
      );
      expect(health.countOf(LibraryIssue.splitAlbum), 3);
      expect(
        health.bucket(LibraryIssue.splitAlbum)!.albums.single.inconsistency,
        AlbumInconsistency.spelledTwoWays,
      );
    });

    test('two spellings of the artist split it just as thoroughly', () {
      final health = analyseLibrary([
        scanned('t1', hash: 'h1', artist: 'The Band', trackNumber: 1),
        scanned('t2', hash: 'h2', artist: 'Teh Band', trackNumber: 2),
      ]);

      expect(health.clusters, hasLength(1));
      expect(health.countOf(LibraryIssue.splitAlbum), 2);
    });

    test('a pressing suffix is not a second record', () {
      final health = analyseLibrary([
        scanned('t1', hash: 'h1', album: 'First Album', trackNumber: 1),
        scanned(
          't2',
          hash: 'h2',
          album: 'First Album (Deluxe Edition)',
          trackNumber: 2,
        ),
      ]);

      expect(health.clusters, hasLength(1));
    });

    test('half a record tagged and half not', () {
      final health = analyseLibrary([
        scanned('t1', hash: 'h1', trackNumber: 1),
        scanned('t2', hash: 'h2', trackNumber: 2),
        scanned(
          't3',
          hash: 'h3',
          artist: 'Unknown Artist',
          albumArtist: 'Unknown Artist',
          trackNumber: 3,
        ),
      ]);

      expect(health.clusters, hasLength(1));
      expect(
        health.bucket(LibraryIssue.splitAlbum)!.albums.single.inconsistency,
        AlbumInconsistency.mixedTagging,
      );
    });

    test('a file with no album at all joins the record it sits beside', () {
      final health = analyseLibrary([
        scanned('t1', hash: 'h1', trackNumber: 1),
        scanned('t2', hash: 'h2', trackNumber: 2),
        scanned(
          't3',
          hash: 'h3',
          album: 'Unknown Album',
          title: '03_track03',
          trackNumber: 3,
        ),
      ]);

      final cluster = health.clusters.single;
      expect(
        cluster.tracks,
        hasLength(3),
        reason:
            'the folder is the only evidence there is, and it is good '
            'evidence',
      );
      expect(cluster.inconsistency, AlbumInconsistency.mixedTagging);
    });

    test('but not when the folder holds several records', () {
      final health = analyseLibrary([
        scanned('t1', hash: 'h1', album: 'First Album', directory: 'loose'),
        scanned('t2', hash: 'h2', album: 'Other Record', directory: 'loose'),
        scanned('t3', hash: 'h3', album: 'Unknown Album', directory: 'loose'),
      ]);

      expect(
        health.clusters
            .where((c) => c.hasName)
            .every((c) => c.tracks.length == 1),
        isTrue,
        reason:
            'a downloads folder must not swallow whichever record shares it',
      );
    });

    test('a hundred untagged files are not one giant split album', () {
      final health = analyseLibrary([
        for (var i = 0; i < 20; i++)
          scanned(
            't$i',
            hash: 'h$i',
            album: 'Unknown Album',
            artist: 'Unknown Artist',
            directory: 'loose$i',
          ),
      ]);

      expect(
        health.countOf(LibraryIssue.splitAlbum),
        0,
        reason: 'there is no record here to be split',
      );
      expect(health.countOf(LibraryIssue.placeholderAlbum), 20);
    });
  });

  test('buckets are ordered by damage, not by size', () {
    final tracks = <Track>[
      // One record in two halves, and forty songs with no genre.
      scanned('a1', hash: 'ha1', album: 'First Album', trackNumber: 1),
      scanned('a2', hash: 'ha2', album: 'Frist Album', trackNumber: 2),
      for (var i = 0; i < 40; i++)
        scanned(
          'g$i',
          hash: 'hg$i',
          album: 'Record $i',
          directory: 'record$i',
          genre: null,
        ),
    ];

    final health = analyseLibrary(tracks);
    final order = health.buckets.map((b) => b.issue).toList();

    expect(order.first, LibraryIssue.splitAlbum);
    expect(order.last, LibraryIssue.noGenre);
    expect(health.countOf(LibraryIssue.noGenre), 40);
    expect(
      health.countOf(LibraryIssue.splitAlbum),
      2,
      reason:
          'twenty times the songs, and still the lesser problem: the '
          'split record is the one somebody can see',
    );
    final weights = order.map((issue) => issue.weight).toList();
    expect(
      weights,
      orderedEquals(([...weights]..sort()).reversed),
      reason: 'worst first, all the way down',
    );
  });

  group('running the lookup over a bucket', () {
    late Directory sandbox;
    late AppDatabase db;
    late LibraryStore library;
    late MetadataService metadata;
    late TaggingRunner runner;
    late _FakeBrainz brainz;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('musicsync_health_');
      final paths = await AppPaths.forRoot(
        Directory(p.join(sandbox.path, 'pc')),
      );
      db = AppDatabase.openInMemory();
      library = LibraryStore(db);
      brainz = _FakeBrainz({
        'first album': _release(
          id: 'mb-first',
          title: 'First Album',
          artist: 'The Band',
          year: 1981,
          titles: ['Opener', 'Second Song', 'Third Song'],
        ),
      });
      metadata = MetadataService(
        database: db,
        library: library,
        paths: paths,
        plugins: PluginManager(database: db, paths: paths),
        client: brainz,
      );
      runner = TaggingRunner(
        metadata: metadata,
        database: db,
        library: library,
      );
    });

    tearDown(() {
      runner.dispose();
      metadata.dispose();
      db.dispose();
      try {
        sandbox.deleteSync(recursive: true);
      } catch (_) {
        // Windows can hold a handle briefly; the temp dir is disposable.
      }
    });

    void seedSplitAlbum() {
      db
        ..upsertTrack(
          scanned(
            't1',
            hash: 'h1',
            title: '01_track01',
            album: 'First Album',
            trackNumber: 1,
          ),
        )
        ..upsertTrack(
          scanned(
            't2',
            hash: 'h2',
            title: '02_track02',
            album: 'Frist Album',
            trackNumber: 2,
          ),
        )
        ..upsertTrack(
          scanned(
            't3',
            hash: 'h3',
            title: '03_track03',
            album: 'First Album',
            trackNumber: 3,
          ),
        );
      library.reload();
    }

    test(
      'a record is one question, however many songs are behind it',
      () async {
        seedSplitAlbum();
        final plan = runner.planFor(library.tracks);

        expect(
          plan.units,
          hasLength(1),
          reason: 'three files, two spellings, one record',
        );
        expect(plan.requestCount, 2, reason: 'a search and a track listing');
        expect(plan.ungroupedRequestCount, 3);

        final run = await runner.run(plan);

        expect(brainz.searchLog, hasLength(1));
        expect(brainz.releaseLog, hasLength(1));
        expect(run.matched, hasLength(1));
      },
    );

    test('and the saving grows with the record', () {
      for (var i = 1; i <= 24; i++) {
        db.upsertTrack(
          scanned('t$i', hash: 'h$i', title: 'Song $i', trackNumber: i),
        );
      }
      library.reload();

      final plan = runner.planFor(library.tracks);
      expect(plan.units, hasLength(1));
      expect(plan.requestCount, 2);
      expect(plan.ungroupedRequestCount, 24);
      // The whole argument for grouping, in one comparison: twenty-six seconds
      // of somebody's afternoon rather than four and a half minutes.
      expect(plan.estimate, lessThan(kLookupGap * 3));
    });

    test('songs with no record to belong to are asked about one at a time', () {
      db
        ..upsertTrack(
          scanned(
            't1',
            hash: 'h1',
            title: 'Loose Song',
            album: 'Unknown Album',
            directory: 'loose1',
          ),
        )
        ..upsertTrack(
          scanned(
            't2',
            hash: 'h2',
            title: 'Another Loose Song',
            album: 'Unknown Album',
            directory: 'loose2',
          ),
        );
      library.reload();

      final plan = runner.planFor(library.tracks);
      expect(plan.trackUnits, 2);
      expect(plan.albumUnits, 0);
      expect(plan.requestCount, 2);
    });

    test('a song with nothing to search with is left out, not guessed at', () {
      db.upsertTrack(
        scanned(
          't1',
          hash: 'h1',
          title: '01_track01',
          artist: 'Unknown Artist',
          albumArtist: 'Unknown Artist',
          album: 'Unknown Album',
          directory: 'loose1',
        ),
      );
      library.reload();

      final plan = runner.planFor(library.tracks);
      expect(plan.units, isEmpty);
      expect(
        plan.skippedUnsearchable,
        hasLength(1),
        reason:
            'a query built from placeholders spends a second of a '
            'donated service to be told nothing',
      );
    });

    test('the estimate is honest about how long a big run takes', () {
      for (var record = 0; record < 60; record++) {
        for (var i = 1; i <= 10; i++) {
          db.upsertTrack(
            scanned(
              'r${record}t$i',
              hash: 'hr${record}t$i',
              title: 'Song $i',
              album: 'Record $record',
              directory: 'record$record',
              trackNumber: i,
            ),
          );
        }
      }
      library.reload();

      final plan = runner.planFor(library.tracks);
      expect(plan.albumUnits, 60);
      expect(plan.requestCount, 120);
      expect(plan.estimate, kLookupGap * 120);
      expect(plan.estimateLabel, 'about 2 min');
      // Covers are fetched on the way in, and only for what somebody accepts,
      // so they are quoted separately rather than folded into the first number.
      expect(plan.artworkEstimate, kLookupGap * 60);
    });

    test('nothing is written until the caller says so', () async {
      seedSplitAlbum();
      final run = await runner.run(runner.planFor(library.tracks));

      expect(run.matched, hasLength(1));
      expect(
        metadata.editedCount,
        0,
        reason: 'a run proposes; it does not decide',
      );

      final proposal = run.matched.single;
      expect(
        proposal.releases,
        isNotEmpty,
        reason:
            'the candidates travel with the proposal, so a person sees '
            'the matches before anything lands',
      );
      expect(proposal.changes.length, 3);

      await runner.apply(run.matched);
      library.reload();

      expect(library.trackById('t1')!.title, 'Opener');
      expect(library.trackById('t2')!.title, 'Second Song');
      expect(library.trackById('t3')!.title, 'Third Song');
      expect(
        library.trackById('t2')!.album,
        'First Album',
        reason: 'and the record stops being two records',
      );
      expect(library.albums, hasLength(1));
    });

    test('a proposal only lists what would actually change', () async {
      seedSplitAlbum();
      final run = await runner.run(runner.planFor(library.tracks));
      final changes = run.matched.single.changes;

      final first = changes.entries.firstWhere((e) => e.key.id == 't1').value;
      expect(first.map((c) => c.field), contains('title'));
      expect(
        first.map((c) => c.field),
        isNot(contains('albumArtist')),
        reason: 'the album artist is already right and saying so is noise',
      );
    });

    test('a correction somebody typed is never overwritten', () async {
      seedSplitAlbum();
      metadata.editTrack(
        library.trackById('t2')!,
        const MetadataDraft(title: 'What It Is Really Called'),
      );
      library.reload();
      expect(db.editFor('h2')!.source, EditSource.manual);

      final run = await runner.run(runner.planFor(library.tracks));
      expect(
        run.matched.single.protectedTracks.single.id,
        't2',
        reason: 'the screen can say so before anybody presses accept',
      );

      final applied = await runner.apply(run.matched);
      library.reload();

      expect(applied.manualKept, 1);
      expect(library.trackById('t2')!.title, 'What It Is Really Called');
      expect(
        db.editFor('h2')!.source,
        EditSource.manual,
        reason: 'the row still holds work somebody did themselves',
      );
      // And the rest of the lookup still reached that song, or fixing one title
      // would have cost it its place on the record.
      expect(library.trackById('t2')!.album, 'First Album');
      expect(library.trackById('t2')!.year, 1981);
      expect(library.trackById('t1')!.title, 'Opener');
    });

    test('work already done is not done again', () async {
      seedSplitAlbum();
      final first = await runner.run(runner.planFor(library.tracks));
      await runner.apply(first.matched);
      library.reload();

      final second = runner.planFor(library.tracks);
      expect(second.units, isEmpty);
      expect(second.skippedAlreadyLookedUp, hasLength(3));
      expect(second.estimate, Duration.zero);

      // Unless somebody asks for it again, which they are allowed to.
      expect(
        runner.planFor(library.tracks, redoFinishedLookups: true).units,
        hasLength(1),
      );
    });

    test('a run can be stopped, and keeps what it already found', () async {
      for (var record = 0; record < 4; record++) {
        db.upsertTrack(
          scanned(
            'r$record',
            hash: 'hr$record',
            title: 'Song',
            album: 'First Album',
            directory: 'record$record',
            albumArtist: 'Band $record',
            artist: 'Band $record',
          ),
        );
      }
      library.reload();

      final plan = runner.planFor(library.tracks);
      expect(plan.units.length, 4);

      // Somebody presses stop while the second lookup is in flight.
      var searches = 0;
      brainz.onSearch = () {
        searches++;
        if (searches == 2) runner.cancel();
      };

      final run = await runner.run(plan);

      expect(run.cancelled, isTrue);
      expect(
        run.proposals,
        hasLength(2),
        reason: 'the unit in flight finishes; the rest are never asked',
      );
      expect(brainz.searchLog, hasLength(2));
      expect(runner.isRunning, isFalse);
      expect(metadata.editedCount, 0);

      // Stopping is not undoing: what was found is still worth applying.
      await runner.apply(run.matched);
      library.reload();
      expect(metadata.editedCount, greaterThan(0));
    });

    test('progress counts songs, because nobody counts in lookups', () async {
      seedSplitAlbum();
      final seen = <TaggingProgress>[];
      await runner.run(runner.planFor(library.tracks), onProgress: seen.add);

      expect(seen, isNotEmpty);
      expect(seen.last.tracksCovered, 3);
      expect(seen.last.fraction, 1.0);
      expect(seen.first.remaining, greaterThan(Duration.zero));
    });

    test(
      'a record MusicBrainz has never heard of is reported, not applied',
      () async {
        db.upsertTrack(
          scanned(
            't1',
            hash: 'h1',
            album: 'Nothing At All',
            directory: 'nothing',
          ),
        );
        library.reload();

        final run = await runner.run(runner.planFor(library.tracks));

        expect(run.matched, isEmpty);
        expect(run.unmatched.single.failure, isNotNull);
        await runner.apply(run.proposals);
        expect(metadata.editedCount, 0);
      },
    );

    test(
      'a dead network stops the run instead of grinding through it',
      () async {
        for (var record = 0; record < 8; record++) {
          db.upsertTrack(
            scanned(
              'r$record',
              hash: 'hr$record',
              album: 'Record $record',
              directory: 'record$record',
            ),
          );
        }
        library.reload();

        final run = await runner.run(runner.planFor(library.tracks));

        expect(run.stoppedOn, isNotNull);
        expect(
          run.proposals,
          hasLength(3),
          reason:
              'three identical failures is a network, not a gap in the '
              'database',
        );
      },
    );
  });
}

/// A stand-in for MusicBrainz.
///
/// Implemented rather than subclassed so that no real [HttpClient] is ever
/// constructed: a test that can reach the network is a test that will one day
/// fail because somebody else's server was busy.
class _FakeBrainz implements MusicBrainzClient {
  _FakeBrainz(this.answers);

  /// Keyed by the album name a search asks about, lowercased.
  final Map<String, ReleaseMatch> answers;

  final List<String> searchLog = [];
  final List<String> releaseLog = [];
  final List<String> recordingLog = [];
  void Function()? onSearch;

  @override
  Future<List<ReleaseMatch>> searchReleases({
    required String album,
    String? artist,
    int limit = 8,
  }) async {
    searchLog.add(album);
    onSearch?.call();
    final match = answers[album.trim().toLowerCase()];
    if (match == null) return const [];
    // A search never carries a track listing, exactly as the real one does not.
    // That is what forces the runner's second request to be visible.
    return [
      ReleaseMatch(
        id: match.id,
        title: match.title,
        artist: match.artist,
        score: 100,
        year: match.year,
        trackCount: match.trackCount,
      ),
    ];
  }

  @override
  Future<List<RecordingMatch>> searchRecordings({
    required String title,
    String? artist,
    String? album,
    int limit = 8,
  }) async {
    recordingLog.add(title);
    return [
      RecordingMatch(
        id: 'rec-$title',
        title: title,
        artist: artist ?? '',
        album: album,
      ),
    ];
  }

  @override
  Future<ReleaseMatch> release(String id) async {
    releaseLog.add(id);
    return answers.values.firstWhere((match) => match.id == id);
  }

  @override
  Future<List<ArtistMatch>> searchArtists({
    required String name,
    int limit = 5,
  }) async => const [];

  @override
  Future<Uint8List?> frontCover(String releaseId, {int size = 500}) async =>
      null;

  @override
  void close() {}
}

ReleaseMatch _release({
  required String id,
  required String title,
  required String artist,
  required List<String> titles,
  int? year,
}) {
  return ReleaseMatch(
    id: id,
    title: title,
    artist: artist,
    score: 100,
    year: year,
    trackCount: titles.length,
    tracks: [
      for (var i = 0; i < titles.length; i++)
        ReleaseTrack(position: i + 1, title: titles[i], artist: artist),
    ],
  );
}
