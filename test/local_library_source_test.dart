import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/metadata/resolver/metadata_query.dart';
import 'package:music_sync/core/metadata/resolver/sources/local_library_source.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/services/library_store.dart';

/// The rest of the library as a metadata source: a bootleg somebody already
/// retagged, sitting a few rows away from the one being fixed now.
void main() {
  Track song(String id, {required String title, required String artist}) =>
      Track(
        id: id,
        hash: 'hash-$id',
        title: title,
        artist: artist,
        albumArtist: artist,
        album: 'Bootlegs',
        duration: const Duration(minutes: 7, seconds: 3),
        format: 'flac',
        fileSize: 4096,
        sourcePath: '/music/$id.flac',
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
      );

  late AppDatabase db;
  late LibraryStore library;

  setUp(() {
    db = AppDatabase.openInMemory();
    db.upsertTracks([
      song(
        'a',
        title: 'Bloom (Extended Intro Mix)',
        artist: 'Sultan + Shepard',
      ),
      song('b', title: 'Unrelated Song', artist: 'Somebody Else'),
    ]);
    library = LibraryStore(db)..reload();
  });

  tearDown(() => db.dispose());

  test('finds a matching track already in the library', () async {
    final source = LocalLibrarySource(library);
    final results = await source.search(
      const MetadataQuery(
        title: 'Bloom (Extended Intro Mix)',
        artists: ['Sultan + Shepard'],
      ),
    );

    expect(results, isNotEmpty);
    expect(results.first.title, 'Bloom (Extended Intro Mix)');
  });

  test('excludes the track being looked up from its own results', () async {
    final source = LocalLibrarySource(library, excludeTrackId: 'a');
    final results = await source.search(
      const MetadataQuery(
        title: 'Bloom (Extended Intro Mix)',
        artists: ['Sultan + Shepard'],
      ),
    );

    expect(results.any((c) => c.providerItemId == 'a'), isFalse);
  });
}
