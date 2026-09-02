import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/app_role.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/core/utils/file_hash.dart';
import 'package:music_sync/design/design.dart';
import 'package:music_sync/features/import/import_music_screen.dart';
import 'package:music_sync/mobile/import/phone_import_service.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

/// Importing music that is already on the phone.
///
/// Everything here runs against real files in a real temporary directory,
/// because every interesting failure in this feature is a filesystem failure:
/// a file that will not open, a tag that is not there, the same bytes arriving
/// twice. A fake would have to invent all three, and would then be testing the
/// invention.
///
/// The MP3s are built byte by byte rather than checked in as fixtures. An ID3v2
/// tag is a header and a run of frames, and writing it out here means a test
/// can say exactly which frames a file carries — including the case that
/// matters most, which is a file carrying none at all.
void main() {
  late Directory sandbox;

  /// Stands in for wherever the system picker hands files over from: iOS's
  /// per-selection sandbox copy, Android's cache copy. The point is that it is
  /// not inside [paths], so the import genuinely has to copy.
  late Directory picked;

  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late PhoneImportService service;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_import_');
    picked = Directory(p.join(sandbox.path, 'picked'))..createSync();
    paths = await AppPaths.forRoot(
      Directory(p.join(sandbox.path, 'store')),
      makeCurrent: false,
    );
    db = AppDatabase.openInMemory();
    library = LibraryStore(db)..reload();
    service = PhoneImportService(database: db, library: library, paths: paths);
  });

  tearDown(() {
    db.dispose();
    sandbox.deleteSync(recursive: true);
  });

  /// Writes an MP3 carrying an ID3v2.3 tag, and a little filler where the
  /// audio frames would be.
  ///
  /// The filler is deliberately not a valid MPEG frame: the parser takes the
  /// ID3 branch as soon as it sees the tag, and a file with no readable frames
  /// is the ordinary shape of a truncated download — which should still import
  /// with its tags intact.
  File seedTagged(
    String name, {
    String? title,
    String? artist,
    String? albumArtist,
    String? album,
    String? track,
    Uint8List? cover,
    int filler = 512,
  }) {
    final frames = <int>[
      if (title != null) ..._textFrame('TIT2', title),
      if (artist != null) ..._textFrame('TPE1', artist),
      if (albumArtist != null) ..._textFrame('TPE2', albumArtist),
      if (album != null) ..._textFrame('TALB', album),
      if (track != null) ..._textFrame('TRCK', track),
      if (cover != null) ..._pictureFrame(cover),
    ];

    final file = File(p.join(picked.path, name));
    file.writeAsBytesSync(<int>[
      ..._id3Header(frames.length),
      ...frames,
      // Unique per file so two songs never share a hash by accident.
      ...List<int>.filled(filler, name.hashCode & 0x7f),
    ]);
    return file;
  }

  /// Writes a file with no tag of any kind, so the extractor has nothing but
  /// the name to go on.
  File seedUntagged(String name, {int bytes = 512}) {
    final file = File(p.join(picked.path, name));
    // Leading zeroes so the bytes cannot accidentally look like an MPEG sync
    // word and send the parser down a branch this test is not about.
    file.writeAsBytesSync(List<int>.filled(bytes, 0));
    return file;
  }

  test('tags are read out of the file, not guessed from its name', () async {
    final file = seedTagged(
      'whatever-the-picker-called-it.mp3',
      title: 'Blue Monday',
      artist: 'New Order',
      albumArtist: 'New Order',
      album: 'Power, Corruption & Lies',
      track: '4',
      cover: Uint8List.fromList(utf8.encode('not really a jpeg, but bytes')),
    );

    final result = await service.importFiles([file.path]);

    expect(result.added, 1);
    expect(result.skipped, isEmpty);

    final imported = db.allTracks().single;
    expect(imported.title, 'Blue Monday');
    expect(imported.artist, 'New Order');
    expect(imported.albumArtist, 'New Order');
    expect(imported.album, 'Power, Corruption & Lies');
    expect(imported.trackNumber, 4);

    // The row is only a song if this device can actually play it: the audio
    // has to be here, and the state has to say so.
    expect(imported.syncState, SyncState.downloaded);
    expect(imported.isPlayableOffline, isTrue);
    expect(imported.localPath, isNotNull);
    expect(File(imported.localPath!).existsSync(), isTrue);
    expect(imported.sourcePath, isNull);
    expect(imported.originDeviceId, isNull);

    // Copied rather than referenced: the file the picker handed over is
    // untouched, and the library's copy lives in the app's own storage.
    expect(file.existsSync(), isTrue);
    expect(p.isWithin(paths.audioDir.path, imported.localPath!), isTrue);
    expect(File(imported.localPath!).lengthSync(), file.lengthSync());

    // One cover, cached under the album's key, exactly where the desktop
    // scanner would have put it.
    expect(imported.artworkPath, isNotNull);
    final artwork = File(imported.artworkPath!);
    expect(artwork.existsSync(), isTrue);
    expect(artwork.lengthSync(), greaterThan(0));
    expect(
      artwork.path,
      paths.artworkFile(
        cacheKeyFor(Track.albumKeyFor(imported.albumArtist, imported.album)),
      ),
    );
  });

  test('an untagged file falls back to its filename', () async {
    final file = seedUntagged('03 - Nobody - Untitled Thing.mp3');

    final result = await service.importFiles([file.path]);

    expect(result.added, 1);
    expect(result.skipped, isEmpty);

    final imported = db.allTracks().single;
    expect(imported.title, 'Untitled Thing');
    expect(imported.artist, 'Nobody');
    expect(imported.trackNumber, 3);
    // The folder above a picked file is a sandbox directory with a generated
    // name, so it is never trusted for an album — admitting the album is
    // unknown beats filing somebody's music under `picked`.
    expect(imported.album, 'Unknown Album');
    expect(imported.isPlayableOffline, isTrue);
  });

  group('the same song twice', () {
    test('a second import of the same file adds nothing', () async {
      final file = seedTagged('song.mp3', title: 'One', artist: 'Someone');

      final first = await service.importFiles([file.path]);
      expect(first.added, 1);
      expect(first.alreadyHad, 0);

      final second = await service.importFiles([file.path]);
      expect(second.added, 0);
      expect(second.alreadyHad, 1);
      expect(second.skipped, isEmpty);

      expect(db.allTracks(), hasLength(1));
      expect(library.trackCount, 1);
      // And the audio was not written a second time under a second id.
      expect(paths.audioDir.listSync().whereType<File>(), hasLength(1));
    });

    test('the same file chosen twice in one selection arrives once', () async {
      final file = seedTagged('song.mp3', title: 'One', artist: 'Someone');

      final result = await service.importFiles([file.path, file.path]);

      expect(result.added, 1);
      expect(result.alreadyHad, 1);
      expect(db.allTracks(), hasLength(1));
    });

    test('two different files with the same tags both arrive', () async {
      // Identity is the bytes, not the title. Two rips of one song are two
      // files and the library is entitled to hold both.
      final a = seedTagged('a.mp3', title: 'One', artist: 'Someone');
      final b = seedTagged('b.mp3', title: 'One', artist: 'Someone');

      final result = await service.importFiles([a.path, b.path]);

      expect(result.added, 2);
      expect(result.alreadyHad, 0);
      expect(db.allTracks(), hasLength(2));
    });

    test(
      'a song the computer described gets filled in rather than duplicated',
      () async {
        final file = seedTagged('song.mp3', title: 'From The File');
        final hash = await hashFile(file);

        // What a paired computer's library looks like on this phone before the
        // audio has ever been fetched.
        db.upsertTrack(
          Track(
            id: 'from-the-computer',
            hash: hash,
            title: 'From The Computer',
            artist: 'Properly Tagged',
            albumArtist: 'Properly Tagged',
            album: 'A Record',
            duration: const Duration(minutes: 3),
            format: 'mp3',
            fileSize: file.lengthSync(),
            dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
            lastModified: DateTime.fromMillisecondsSinceEpoch(1000),
            originDeviceId: 'a-laptop',
          ),
        );
        library.reload();

        final result = await service.importFiles([file.path]);

        expect(result.added, 1);
        expect(db.allTracks(), hasLength(1));

        final row = db.allTracks().single;
        expect(row.id, 'from-the-computer');
        // The computer's tags are better than a filename, so they stand.
        expect(row.title, 'From The Computer');
        expect(row.originDeviceId, 'a-laptop');
        // And the phone now holds the audio.
        expect(row.syncState, SyncState.downloaded);
        expect(row.isPlayableOffline, isTrue);
        expect(File(row.localPath!).existsSync(), isTrue);
      },
    );
  });

  test('one bad file does not cost the rest of the batch', () async {
    final good = seedTagged('good.mp3', title: 'Fine', artist: 'Someone');
    final alsoGood = seedUntagged('Another - Song.mp3');
    final empty = File(p.join(picked.path, 'empty.mp3'))
      ..writeAsBytesSync(const <int>[]);
    final notAudio = File(p.join(picked.path, 'sleeve notes.txt'))
      ..writeAsStringSync('nothing to play here');
    final vanished = p.join(picked.path, 'gone.mp3');

    final result = await service.importFiles([
      good.path,
      empty.path,
      notAudio.path,
      vanished,
      alsoGood.path,
    ]);

    expect(result.added, 2);
    expect(db.allTracks(), hasLength(2));
    expect(
      db.allTracks().map((t) => t.title),
      containsAll(<String>['Fine', 'Song']),
    );

    expect(result.skipped, hasLength(3));
    expect(
      result.skipped.map((s) => s.name),
      containsAll(<String>['empty.mp3', 'sleeve notes.txt', 'gone.mp3']),
    );

    // Plain words on the way out, and the technical half kept off the screen
    // but not thrown away.
    for (final skip in result.skipped) {
      expect(skip.reason, isNotEmpty);
      expect(skip.reason, isNot(contains('Exception')));
      expect(skip.reason, isNot(contains('errno')));
      expect(skip.reason, isNot(contains(sandbox.path)));
    }
    expect(
      result.skipped.firstWhere((s) => s.name == 'sleeve notes.txt').reason,
      contains('cannot play'),
    );

    // Nothing half-copied was left behind in the staging area.
    expect(paths.tempDir.listSync(), isEmpty);
  });

  test('the finished figures describe the library, not just the run', () async {
    final one = seedTagged(
      'one.mp3',
      title: 'One',
      artist: 'A',
      albumArtist: 'A',
      album: 'First',
    );
    final two = seedTagged(
      'two.mp3',
      title: 'Two',
      artist: 'A',
      albumArtist: 'A',
      album: 'First',
    );
    final three = seedTagged(
      'three.mp3',
      title: 'Three',
      artist: 'B',
      albumArtist: 'B',
      album: 'Second',
    );

    await service.importFiles([one.path, two.path]);
    final second = await service.importFiles([three.path]);

    expect(second.added, 1);
    expect(second.librarySongs, 3);
    expect(second.libraryAlbums, 2);
    expect(second.libraryArtists, 2);
  });

  group('the screen', () {
    /// The flow's first face, which is the only one reachable without a system
    /// picker — and the one that matters most, because it is what stands
    /// between a stranger and a document browser appearing over an app they
    /// have not decided about yet.
    ///
    /// Pumped on both grounds and at the narrowest phone width the type scale
    /// has a step for, since the app defaults to `ThemeMode.system` and a hero
    /// headline is exactly the thing that overflows when it is not checked.
    Future<void> pumpScreen(WidgetTester tester, ThemeData theme) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            Provider<AppRole>.value(value: AppRole.mobile),
            Provider<AppDatabase>.value(value: db),
            ChangeNotifierProvider<LibraryStore>.value(value: library),
          ],
          child: MaterialApp(theme: theme, home: const ImportMusicScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    setUp(() async {
      // The screen reads storage off the process-wide singleton, so the
      // sandbox has to be the current one for the duration of these.
      await AppPaths.forRoot(Directory(p.join(sandbox.path, 'store')));
    });

    for (final (name, theme) in <(String, ThemeData)>[
      ('dark', AppTheme.dark()),
      ('light', AppTheme.light()),
    ]) {
      testWidgets(
        'explains itself before opening a picker on the $name ground',
        (tester) async {
          await pumpScreen(tester, theme);

          expect(find.text("WHERE'S\nYOUR MUSIC?"), findsOneWidget);
          expect(find.text('Choose files'), findsOneWidget);
          // The two promises that make this answerable: nothing is uploaded, and
          // nothing is being asked for beyond the files themselves.
          expect(find.textContaining('leaves the phone'), findsOneWidget);
          expect(find.text('NO PERMISSION NEEDED'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  test('progress is counted rather than invented', () async {
    final files = [
      for (var i = 0; i < 3; i++)
        seedTagged('track $i.mp3', title: 'Song $i', album: 'One Record'),
    ];

    final seen = <PhoneImportProgress>[];
    await service.importFiles(
      files.map((f) => f.path).toList(),
      onProgress: seen.add,
    );

    expect(
      seen.map((p) => p.phase).toSet(),
      containsAll(<PhoneImportPhase>[
        PhoneImportPhase.copying,
        PhoneImportPhase.reading,
        PhoneImportPhase.artwork,
        PhoneImportPhase.indexing,
      ]),
    );

    final copying = seen
        .where((p) => p.phase == PhoneImportPhase.copying)
        .toList();
    expect(copying.every((p) => p.total == 3), isTrue);
    expect(copying.last.done, 3);
    expect(copying.last.fraction, 1.0);

    // One album, so one cover to look for — not three.
    final artwork = seen
        .where((p) => p.phase == PhoneImportPhase.artwork)
        .toList();
    expect(artwork.last.total, 1);

    for (final progress in seen) {
      final fraction = progress.fraction;
      if (fraction != null) expect(fraction, inInclusiveRange(0.0, 1.0));
    }
  });
}

/// An ID3v2.3 tag header announcing [size] bytes of frames after it.
///
/// The size is sync-safe — seven bits per byte — which is the one part of the
/// header a hand-written tag usually gets wrong.
List<int> _id3Header(int size) => <int>[
  0x49, 0x44, 0x33, // "ID3"
  0x03, 0x00, // v2.3.0
  0x00, // no flags
  (size >> 21) & 0x7f,
  (size >> 14) & 0x7f,
  (size >> 7) & 0x7f,
  size & 0x7f,
];

/// A text frame: header, then an encoding byte and Latin-1 text.
///
/// Frame sizes in v2.3 are plain big-endian, unlike the tag size above and
/// unlike v2.4 — which is exactly the kind of detail worth writing out rather
/// than trusting a library to round-trip.
List<int> _textFrame(String id, String value) {
  final payload = <int>[0x00, ...latin1.encode(value)];
  return <int>[...id.codeUnits, ..._beUint32(payload.length), 0, 0, ...payload];
}

/// An APIC frame carrying a front cover.
List<int> _pictureFrame(Uint8List image) {
  final payload = <int>[
    0x00, // Latin-1
    ...'image/jpeg'.codeUnits, 0x00,
    0x03, // front cover
    0x00, // empty description
    ...image,
  ];
  return <int>[
    ...'APIC'.codeUnits,
    ..._beUint32(payload.length),
    0,
    0,
    ...payload,
  ];
}

List<int> _beUint32(int value) => <int>[
  (value >> 24) & 0xff,
  (value >> 16) & 0xff,
  (value >> 8) & 0xff,
  value & 0xff,
];
