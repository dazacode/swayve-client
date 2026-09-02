import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_facts.dart';
import 'package:music_sync/core/services/library_store.dart';
import 'package:path/path.dart' as p;

/// The honest shape of a library, for the one moment that gets to say so out
/// loud: right after it has just been set up.
///
/// The load-bearing property is silence: below [LibraryFacts.minimumSongsForFacts]
/// neither [LibraryFacts.topArtist] nor [LibraryFacts.oldestYear] may say
/// anything, however lopsided the handful of songs happens to be — a small
/// library that is honestly reported as small is worth more than one guessing
/// at a pattern that is not really there.
void main() {
  late AppDatabase db;
  late LibraryStore library;

  setUp(() {
    db = AppDatabase.openInMemory();
    library = LibraryStore(db);
  });

  tearDown(() => db.dispose());

  Track track(
    String id, {
    required String artist,
    String album = 'Some Album',
    int? year,
  }) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: 'Song $id',
      artist: artist,
      albumArtist: artist,
      album: album,
      year: year,
      duration: const Duration(minutes: 3),
      format: 'flac',
      fileSize: 10 * 1024 * 1024,
      sourcePath: p.join('/music', '$id.flac'),
      dateAdded: DateTime(2026),
      lastModified: DateTime(2026),
      syncState: SyncState.downloaded,
      spec: const AudioSpec(codec: AudioCodec.flac, bitDepth: 16),
    );
  }

  void seed(List<Track> tracks) {
    for (final t in tracks) {
      db.upsertTrack(t);
    }
    library.reload();
  }

  test('counts songs, albums and artists regardless of size', () {
    seed([
      track('t1', artist: 'A', album: 'One'),
      track('t2', artist: 'A', album: 'One'),
      track('t3', artist: 'B', album: 'Two'),
    ]);

    final facts = LibraryFacts.of(library);
    expect(facts.songs, 3);
    expect(facts.albums, 2);
    expect(facts.artists, 2);
  });

  test('says nothing about a top artist or an oldest year below the floor', () {
    // Ten copies of the same artist and year — a real pattern, and still
    // below the honesty floor. A guess dressed as an insight is worse than no
    // insight at all.
    seed([
      for (var i = 0; i < 10; i++)
        track('t$i', artist: 'Radiohead', album: 'One', year: 1997),
    ]);

    final facts = LibraryFacts.of(library);
    expect(facts.songs, lessThan(LibraryFacts.minimumSongsForFacts));
    expect(facts.topArtist, isNull);
    expect(facts.oldestYear, isNull);
    expect(facts.sentence, isNull);
  });

  test('names a top artist and an oldest year once the library clears it', () {
    final tracks = [
      for (var i = 0; i < 15; i++)
        track('r$i', artist: 'Radiohead', album: 'Album $i', year: 1997 + i),
      for (var i = 0; i < 5; i++)
        track('o$i', artist: 'Other Artist', album: 'Other $i', year: 2010),
    ];
    seed(tracks);

    final facts = LibraryFacts.of(library);
    expect(
      facts.songs,
      greaterThanOrEqualTo(LibraryFacts.minimumSongsForFacts),
    );
    expect(facts.topArtist, 'Radiohead');
    expect(facts.oldestYear, 1997);
    expect(facts.sentence, contains('Radiohead'));
    expect(facts.sentence, contains('1997'));
  });

  test(
    'a tie for the most-represented artist says nothing rather than guess',
    () {
      final tracks = [
        for (var i = 0; i < 10; i++)
          track('a$i', artist: 'Artist A', year: 2000),
        for (var i = 0; i < 10; i++)
          track('b$i', artist: 'Artist B', year: 2000),
      ];
      seed(tracks);

      final facts = LibraryFacts.of(library);
      expect(facts.songs, 20);
      expect(facts.topArtist, isNull);
      // The year is not tied, so it can still say something even though the
      // artist cannot — the two facts are independent.
      expect(facts.oldestYear, 2000);
    },
  );

  test('an implausible year is treated as absent, not as the oldest', () {
    final tracks = [
      for (var i = 0; i < 19; i++)
        track('t$i', artist: 'Artist', year: 2005 + i % 3),
      // A stray 0 or 9999 from a broken tag should not win "oldest" or
      // "newest" outright.
      track('bad', artist: 'Artist', year: 0),
    ];
    seed(tracks);

    final facts = LibraryFacts.of(library);
    expect(facts.oldestYear, isNot(0));
    expect(facts.oldestYear, 2005);
  });
}
