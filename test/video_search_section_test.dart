import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_store.dart';

/// A search that reaches a service's uploads, and keeps them apart from its
/// catalogue.
///
/// The whole point of the separation is that neither half costs the other
/// anything. A search must be able to find a remix that exists nowhere but
/// YouTube; it must also not bury a record under thirty covers of its single.
/// One list cannot do both, so there are two, and these prove the row survives
/// the round trip through the database that the two are built from.
void main() {
  Track song(
    String id, {
    required String title,
    String album = 'A Record',
    bool isVideo = false,
    String? mediaId,
  }) => Track(
    id: id,
    hash: 'hash-$id',
    title: title,
    artist: 'Aster Vale',
    albumArtist: 'Aster Vale',
    album: album,
    mediaId: mediaId,
    duration: const Duration(minutes: 3),
    format: 'm4a',
    fileSize: 0,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
    isVideo: isVideo,
  );

  late AppDatabase db;
  late LibraryStore library;

  setUp(() {
    db = AppDatabase.openInMemory();
    db.upsertTracks([
      song('s1', title: 'Nightdrive'),
      song('v1', title: 'Nightdrive (unreleased demo)', isVideo: true),
      song('v2', title: 'Nightdrive — live at the Barrowland', isVideo: true),
    ]);
    library = LibraryStore(db)..reload();
  });

  tearDown(() => db.dispose());

  test('the flag survives the database', () {
    // It is a column rather than something worked out at read time, so a phone
    // that was closed and reopened still knows which of its rows are uploads.
    final rows = db.tracksByIds(['s1', 'v1']);

    expect(rows['s1']!.isVideo, isFalse);
    expect(rows['v1']!.isVideo, isTrue);
  });

  test('a song off a disk is not an upload', () {
    // The absence of a claim, not an assertion. Nothing has ever asked a file
    // in a music folder what it is, and the column defaults accordingly — which
    // is what makes the migration a no-op for every library that predates it.
    final scanned = song('local', title: 'Something Ripped From A CD');
    db.upsertTracks([scanned]);

    expect(db.tracksByIds(['local'])['local']!.isVideo, isFalse);
  });

  test('a search returns the two halves separately', () {
    final results = library.search('nightdrive');

    expect(results.tracks.map((Track t) => t.id), ['s1']);
    expect(results.videos.map((Track t) => t.id), ['v1', 'v2']);
    expect(
      results.total,
      greaterThanOrEqualTo(3),
      reason:
          'Both halves count. A result set that reported only its songs '
          'would draw "NO MATCHES" over a screen with two matches on it.',
    );
  });

  test('an upload-only match is still a match', () {
    final results = library.search('unreleased');

    expect(results.tracks, isEmpty);
    expect(results.videos.single.id, 'v1');
    expect(
      results.isEmpty,
      isFalse,
      reason:
          'This is the case the whole feature exists for: a song that is '
          'on the service and not in its catalogue. Reporting it as nothing '
          'found would be the app saying a song somebody can hear right now '
          'does not exist.',
    );
  });

  group('several words narrow rather than exclude', () {
    setUp(() {
      // What a real service answers with. Search "nine vicious type beat" and
      // the uploads that come back mostly carry those words with other words
      // between them — which is what an upload title looks like.
      db.upsertTracks([
        song(
          'u1',
          title: '[free] nine vicious type beat - rick n morty',
          isVideo: true,
        ),
        song(
          'u2',
          title: '(free) nine vicious sample type beat - "only u"',
          isVideo: true,
        ),
        song(
          'u3',
          title: '[free] nine vicious + patrick + emotions type beat',
          isVideo: true,
        ),
      ]);
      library.reload();
    });

    test('words may be spread through the title', () {
      final results = library.search('nine vicious type beat');

      expect(
        results.videos.map((Track t) => t.id),
        containsAll(<String>['u1', 'u2', 'u3']),
        reason:
            'Asking for the four words as one unbroken string matched only '
            'the one upload that happens to carry them that way. The service '
            'had already judged all three to be answers to this query, and the '
            'app re-judged them with a stricter rule and threw two away — so '
            'the section looked empty rather than filtered.',
      );
    });

    test('a word that is nowhere still excludes', () {
      final results = library.search('nine vicious harpsichord');

      expect(
        results.videos,
        isEmpty,
        reason:
            'Every word has to appear somewhere. Matching on any one of '
            'them would make each extra word widen the search, which is the '
            'opposite of what typing another word means.',
      );
    });

    test('the words may be spread across different fields', () {
      final results = library.search('nightdrive aster');

      expect(
        results.tracks.map((Track t) => t.id),
        ['s1'],
        reason:
            'One word is the title and the other is the artist, and no '
            'single field has ever contained both. "Kanye graduation" is the '
            'same shape and is a perfectly ordinary thing to type.',
      );
    });

    test('one word behaves exactly as it always did', () {
      expect(library.search('nightdrive').tracks.map((Track t) => t.id), [
        's1',
      ]);
      expect(library.search('unreleased').videos.single.id, 'v1');
    });
  });

  test('a result set is not cut short', () {
    // Past every ceiling this used to have: sixty songs, forty uploads,
    // twenty-four albums.
    db.upsertTracks(<Track>[
      for (var i = 0; i < 90; i++)
        song('m$i', title: 'Marathon $i', album: 'Marathon Record $i'),
      for (var i = 0; i < 70; i++)
        song('mv$i', title: 'Marathon upload $i', isVideo: true),
    ]);
    library.reload();

    final results = library.search('marathon');

    expect(
      results.tracks,
      hasLength(90),
      reason:
          'The ceiling was defended as the number a phone screen can show '
          'before somebody stops reading, which describes a page and was '
          'applied as a limit. The rows are built lazily by the sliver, so it '
          'never saved the work it was defending against — all it did was '
          'decide on the reader\'s behalf that the answer was over.',
    );
    expect(results.videos, hasLength(70));
    expect(
      results.albums.length,
      greaterThan(24),
      reason:
          'The album ceiling went with the others, and for the same '
          'reason.',
    );
  });

  group('an upload naming no release', () {
    test('is not offered as an album to open', () {
      db.upsertTracks([
        song(
          'pv1',
          title: 'Nightdrive (Official Video)',
          album: '',
          isVideo: true,
          mediaId: 'swayve://plugin/pv1',
        ),
      ]);
      library.reload();

      final results = library.search('nightdrive');

      expect(
        results.albums,
        isEmpty,
        reason:
            'A search result offering to open "the album" of a video '
            'that named no release is a tap that lands on the exact song '
            'already sitting in the results above it.',
      );
    });

    test('two unrelated uploads by the same artist stay two albums', () {
      db.upsertTracks([
        song(
          'pv1',
          title: 'First Upload',
          album: '',
          isVideo: true,
          mediaId: 'swayve://plugin/pv1',
        ),
        song(
          'pv2',
          title: 'Second Upload',
          album: '',
          isVideo: true,
          mediaId: 'swayve://plugin/pv2',
        ),
      ]);
      library.reload();

      expect(
        library.albums.map((a) => a.tracks.map((t) => t.id).toList()),
        containsAll(<List<String>>[
          ['pv1'],
          ['pv2'],
        ]),
        reason:
            'Neither upload named a release, so grouping them by artist '
            'alone would fold two unrelated uploads into one album, and '
            'opening either would open both.',
      );
    });
  });
}
