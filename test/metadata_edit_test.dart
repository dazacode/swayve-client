import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/collections.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/track_edit.dart';
import 'package:music_sync/core/services/app_paths.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:music_sync/desktop/metadata/metadata_service.dart';
import 'package:music_sync/core/metadata/musicbrainz.dart';
import 'package:path/path.dart' as p;

/// Correcting what the library says, without touching what the files say.
///
/// The property everything else rests on: an edit lives beside the scanned
/// data rather than inside it, keyed by the file's content hash. That is what
/// lets a rescan be destructive, a rebuild throw away every id, and a phone
/// keep every downloaded byte — all while the correction survives.
void main() {
  late Directory sandbox;
  late AppPaths paths;
  late AppDatabase db;
  late LibraryStore library;
  late MetadataService metadata;

  Track scanned(
    String id, {
    required String hash,
    String title = 'Untitled Track',
    String artist = 'Unknown Artist',
    String album = 'Unknown Album',
    String? albumArtist,
    int? trackNumber,
    int? year,
    String? genre,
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
      duration: const Duration(minutes: 4),
      format: 'flac',
      fileSize: 30 * 1024 * 1024,
      sourcePath: '/music/$id.flac',
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      syncState: SyncState.downloaded,
      spec: const AudioSpec(codec: AudioCodec.flac, bitDepth: 16),
    );
  }

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('musicsync_meta_');
    paths = await AppPaths.forRoot(Directory(p.join(sandbox.path, 'pc')));
    db = AppDatabase.openInMemory();
    library = LibraryStore(db);
    metadata = MetadataService(database: db, library: library, paths: paths);
  });

  tearDown(() {
    metadata.dispose();
    db.dispose();
    try {
      sandbox.deleteSync(recursive: true);
    } catch (_) {
      // Windows can hold a handle briefly; the temp dir is disposable.
    }
  });

  group('an edit overrides the file, and only where it says something', () {
    test('a corrected field wins, an untouched one does not', () {
      db.upsertTrack(scanned('t1',
          hash: 'h1', title: 'Trak 1', artist: 'Teh Band', album: 'Demoz'));
      library.reload();

      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Track One', album: 'Demos'),
      );
      library.reload();

      final track = library.trackById('t1')!;
      expect(track.title, 'Track One');
      expect(track.album, 'Demos');
      expect(track.artist, 'Teh Band', reason: 'nothing was said about artist');
    });

    test('clearing a box puts the file\'s own value back', () {
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'Real Title'));
      library.reload();

      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Typo'),
      );
      library.reload();
      expect(library.trackById('t1')!.title, 'Typo');

      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: '   '),
      );
      library.reload();

      expect(library.trackById('t1')!.title, 'Real Title');
      expect(metadata.editFor(library.trackById('t1')!), isNull,
          reason: 'an edit that overrides nothing should not be stored at all');
    });

    test('typing exactly what the file already says is not an edit', () {
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'As Recorded'));
      library.reload();

      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'As Recorded'),
      );
      library.reload();

      expect(metadata.editFor(library.trackById('t1')!), isNull);
      expect(metadata.editedCount, 0);
    });

    test('year and genre round-trip', () {
      db.upsertTrack(scanned('t1', hash: 'h1'));
      library.reload();

      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(year: 1979, genre: 'Post-Punk'),
      );
      library.reload();

      final track = library.trackById('t1')!;
      expect(track.year, 1979);
      expect(track.genre, 'Post-Punk');
    });
  });

  group('an album edit leaves the songs their own', () {
    Album seedAlbum() {
      for (var i = 1; i <= 3; i++) {
        db.upsertTrack(scanned('t$i',
            hash: 'h$i',
            title: 'Song $i',
            artist: 'The Band',
            album: 'Frist Album',
            trackNumber: i));
      }
      library.reload();
      return library.albums.first;
    }

    test('the album-wide field lands on every track', () {
      metadata.editAlbum(
        seedAlbum(),
        const MetadataDraft(album: 'First Album', year: 1981),
      );
      library.reload();

      for (final track in library.tracks) {
        expect(track.album, 'First Album');
        expect(track.year, 1981);
      }
    });

    test('and the titles are not flattened along with it', () {
      metadata.editAlbum(seedAlbum(), const MetadataDraft(album: 'First Album'));
      library.reload();

      expect(
        library.tracks.map((t) => t.title).toSet(),
        {'Song 1', 'Song 2', 'Song 3'},
        reason: 'an album-wide change must not overwrite three distinct titles',
      );
    });

    test('one save covers the album and its tracks together', () {
      final album = seedAlbum();
      final before = db.getIntSetting(SettingKeys.libraryVersion);

      metadata.applyEdits(
        album: album,
        albumWide: const MetadataDraft(album: 'First Album'),
        perTrack: {
          for (final track in album.tracks)
            track.id: MetadataDraft(title: 'Renamed ${track.trackNumber}'),
        },
      );

      // One bump, not four. Every bump tells paired phones to come and look.
      expect(db.getIntSetting(SettingKeys.libraryVersion), before + 1);

      library.reload();
      expect(library.tracks.every((t) => t.album == 'First Album'), isTrue);
      expect(library.trackById('t2')!.title, 'Renamed 2');
    });
  });

  group('corrections survive the things that destroy scanned data', () {
    test('a rescan that rewrites the row', () {
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'Bad Title'));
      library.reload();
      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Good Title'),
      );

      // What a rescan does: the same file, read again, written over the top.
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'Bad Title'));
      library.reload();

      expect(library.trackById('t1')!.title, 'Good Title');
    });

    test('a full rebuild that throws away every id', () {
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'Bad Title'));
      library.reload();
      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Good Title'),
      );

      // "Rebuild library": the track table is emptied and re-imported, and the
      // file comes back under a brand new id.
      db.clearTracks();
      db.upsertTrack(scanned('rebuilt-id', hash: 'h1', title: 'Bad Title'));
      library.reload();

      final track = library.trackById('rebuilt-id')!;
      expect(track.title, 'Good Title',
          reason: 'the edit is keyed by content hash, which the file kept');
    });

    test('but not a file whose audio actually changed', () {
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'Bad Title'));
      library.reload();
      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Good Title'),
      );

      // A different recording at the same path hashes differently, and has no
      // claim on a correction made about the old one.
      db.upsertTrack(scanned('t1', hash: 'different', title: 'Bad Title'));
      library.reload();

      expect(library.trackById('t1')!.title, 'Bad Title');
    });
  });

  group('what the phone is told', () {
    test('an edit changes the metadata and not the hash', () {
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'Bad Title'));
      library.reload();
      final before = library.trackById('t1')!;

      metadata.editTrack(before, const MetadataDraft(title: 'Good Title'));
      library.reload();
      final after = library.trackById('t1')!;

      expect(after.title, 'Good Title');
      // This is the whole reason corrections are not written into the audio
      // files. The hash is how a phone recognises a song it already holds, so
      // leaving it alone is what makes fixing an album free rather than a
      // full re-download of it on every paired device.
      expect(after.hash, before.hash);
      expect(after.fileSize, before.fileSize);
      expect(after.sourcePath, before.sourcePath);
    });

    test('the corrected values are what goes over the wire', () {
      db.upsertTrack(scanned('t1',
          hash: 'h1', title: 'Bad Title', album: 'Bad Album'));
      library.reload();
      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Good Title', album: 'Good Album', year: 1999),
      );
      library.reload();

      final wire = library.trackById('t1')!.toWireJson(hasArtwork: false);
      expect(wire['title'], 'Good Title');
      expect(wire['album'], 'Good Album');
      expect(wire['year'], 1999);
      expect(wire['hash'], 'h1');

      // And the phone rebuilds exactly that, having never seen the tag.
      final onPhone = Track.fromWireJson(wire);
      expect(onPhone.title, 'Good Title');
      expect(onPhone.year, 1999);
      expect(onPhone.hash, 'h1');
    });

    test('an edit bumps the library version so phones come and look', () {
      db.upsertTrack(scanned('t1', hash: 'h1'));
      library.reload();
      final before = db.getIntSetting(SettingKeys.libraryVersion);

      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Changed'),
      );

      expect(db.getIntSetting(SettingKeys.libraryVersion), greaterThan(before));
    });
  });

  group('reverting and renaming', () {
    test('revert puts a track back to its file', () {
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'From The File'));
      library.reload();
      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Typed By Hand'),
      );
      library.reload();

      metadata.revert([library.trackById('t1')!]);
      library.reload();

      expect(library.trackById('t1')!.title, 'From The File');
      expect(metadata.editedCount, 0);
    });

    test('renaming an artist reaches every track that used the old name', () {
      db.upsertTrack(scanned('t1', hash: 'h1', artist: 'Bech'));
      db.upsertTrack(scanned('t2', hash: 'h2', artist: 'Bech'));
      db.upsertTrack(scanned('t3', hash: 'h3', artist: 'Someone Else'));
      library.reload();

      metadata.renameArtist('Bech', 'Beck');
      library.reload();

      expect(library.trackById('t1')!.artist, 'Beck');
      expect(library.trackById('t2')!.artist, 'Beck');
      expect(library.trackById('t3')!.artist, 'Someone Else');
    });
  });

  test('an edit records where it came from', () {
    db.upsertTrack(scanned('t1', hash: 'h1'));
    library.reload();
    metadata.editTrack(
      library.trackById('t1')!,
      const MetadataDraft(title: 'By Hand'),
    );

    expect(metadata.editFor(library.trackById('t1')!)!.source,
        EditSource.manual);
  });

  group('one song at a time', () {
    test('a hand correction reaches a single track and no other', () {
      db.upsertTrack(scanned('t1', hash: 'h1', title: 'Trak 1', album: 'Demoz'));
      db.upsertTrack(scanned('t2', hash: 'h2', title: 'Trak 2', album: 'Demoz'));
      library.reload();

      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Track One', trackNumber: 1),
      );
      library.reload();

      expect(library.trackById('t1')!.title, 'Track One');
      expect(library.trackById('t1')!.trackNumber, 1);
      // The album around it is untouched: this is the point of a per-song
      // editor, as against opening the whole record to fix one name.
      expect(library.trackById('t2')!.title, 'Trak 2');
      expect(metadata.editedCount, 1);
    });

    test('an accepted recording fills in the song and leaves its place alone',
        () {
      db.upsertTrack(scanned(
        't1',
        hash: 'h1',
        title: 'trakc 03',
        artist: 'Teh Band',
        album: 'Demoz',
        trackNumber: 3,
      ));
      library.reload();

      metadata.applyRecording(
        track: library.trackById('t1')!,
        match: const RecordingMatch(
          id: 'mbid-1',
          title: 'The Real Title',
          artist: 'The Band',
          album: 'The Real Album',
          year: 1979,
        ),
      );
      library.reload();

      final fixed = library.trackById('t1')!;
      expect(fixed.title, 'The Real Title');
      expect(fixed.artist, 'The Band');
      expect(fixed.album, 'The Real Album');
      expect(fixed.year, 1979);
      // A recording sits at a different position on every release that carries
      // it, so its number here would be a fact about someone else's pressing.
      expect(fixed.trackNumber, 3);
      expect(metadata.editFor(fixed)!.source, EditSource.musicBrainz);
    });

    test('a correction on one song still tells the phones once', () {
      db.upsertTrack(scanned('t1', hash: 'h1'));
      library.reload();
      final before = db.getIntSetting(SettingKeys.libraryVersion);

      metadata.editTrack(
        library.trackById('t1')!,
        const MetadataDraft(title: 'Fixed'),
      );

      expect(db.getIntSetting(SettingKeys.libraryVersion), greaterThan(before));
    });
  });

  /// A [ReleaseMatch] field is empty exactly when MusicBrainz named nothing for
  /// it, and an empty answer must never be written as though it were an answer.
  ///
  /// This is the bug these tests exist for: the client used to substitute the
  /// words "Unknown artist" for a release with no credit, [applyRelease] wrote
  /// that to every track filed under the record, and a shelf of correctly
  /// credited songs was renamed to a placeholder. The lookup goes over the top
  /// of what somebody already has, so "no opinion" and "the opinion that you
  /// have nobody" cannot be the same value.
  group('a lookup that knows nothing writes nothing', () {
    /// A release carrying its own listing, so [MetadataService.applyRelease]
    /// needs no network: it only fetches when `tracks` is empty.
    ReleaseMatch release({
      String title = 'The Real Album',
      String artist = 'The Real Artist',
      int? year = 1979,
    }) =>
        ReleaseMatch(
          id: 'mbid-1',
          title: title,
          artist: artist,
          score: 100,
          year: year,
          tracks: const [
            ReleaseTrack(
              position: 1,
              title: 'The Real Title',
              artist: 'The Real Artist',
              lengthMs: 4 * 60 * 1000,
            ),
          ],
        );

    Album oneSong() {
      db.upsertTrack(scanned(
        't1',
        hash: 'h1',
        title: 'trakc 01',
        artist: 'Teh Band',
        albumArtist: 'Teh Band',
        album: 'Demoz',
        trackNumber: 1,
      ));
      library.reload();
      return Album(
        key: 'demoz',
        name: 'Demoz',
        artist: 'Teh Band',
        tracks: [library.trackById('t1')!],
      );
    }

    test('an uncredited release leaves the artist somebody already had',
        () async {
      final album = oneSong();

      await metadata.applyRelease(
        album: album,
        release: release(artist: ''),
        includeArtwork: false,
      );
      library.reload();

      final after = library.trackById('t1')!;
      // The one that matters: not renamed to a placeholder, and not blanked.
      expect(after.albumArtist, 'Teh Band');
      // Everything the release *did* say still lands, so a missing credit
      // costs the credit rather than the whole correction.
      expect(after.album, 'The Real Album');
      expect(after.title, 'The Real Title');
      expect(after.year, 1979);
    });

    test('an untitled release leaves the album somebody already had', () async {
      final album = oneSong();

      await metadata.applyRelease(
        album: album,
        release: release(title: ''),
        includeArtwork: false,
      );
      library.reload();

      final after = library.trackById('t1')!;
      expect(after.album, 'Demoz');
      expect(after.albumArtist, 'The Real Artist');
    });

    test('a release that knows nothing at all is a no-op on the names',
        () async {
      final album = oneSong();

      await metadata.applyRelease(
        album: album,
        release: release(title: '', artist: '', year: null),
        includeArtwork: false,
      );
      library.reload();

      final after = library.trackById('t1')!;
      expect(after.album, 'Demoz');
      expect(after.albumArtist, 'Teh Band');
      expect(after.year, isNull);
    });

    test('an uncredited recording leaves the song its own artist', () {
      db.upsertTrack(scanned(
        't1',
        hash: 'h1',
        title: 'trakc 03',
        artist: 'Teh Band',
        album: 'Demoz',
      ));
      library.reload();

      metadata.applyRecording(
        track: library.trackById('t1')!,
        match: const RecordingMatch(
          id: 'mbid-1',
          title: 'The Real Title',
          artist: '',
          album: 'The Real Album',
        ),
      );
      library.reload();

      final after = library.trackById('t1')!;
      expect(after.artist, 'Teh Band');
      expect(after.title, 'The Real Title');
    });

    test('the placeholder is a caption, not a stored value', () {
      // Kept apart deliberately: a person choosing between eight pressings
      // needs to see *something* on the row, and that is the only place the
      // words belong.
      const nameless = ReleaseMatch(id: 'x', title: '', artist: '', score: 0);
      expect(nameless.artist, isEmpty);
      expect(nameless.title, isEmpty);
      expect(nameless.displayArtist, 'No credited artist');
      expect(nameless.displayTitle, 'Untitled release');

      const credited =
          ReleaseMatch(id: 'y', title: 'Abbey Road', artist: 'The Beatles', score: 0);
      expect(credited.displayArtist, 'The Beatles');
      expect(credited.displayTitle, 'Abbey Road');
    });
  });
}
