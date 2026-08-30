import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/database/app_database.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/models/track_edit.dart';

/// The iOS app container's UUID changes on every install, so every absolute
/// path the library has written down stops resolving while the files it names
/// are still there under a new address. `AppDatabase.repairStoragePaths` is the
/// prefix swap that puts them back; these are the cases it has to get right.
///
/// Written with POSIX paths throughout because the failure is an iOS one, and
/// the seam the repair keys on (`MusicSync/<role>`) is built with the host
/// platform's separator — so the fixtures state the separator rather than
/// borrowing whatever the machine running the test happens to use.
Track _track({
  required String id,
  String? artworkPath,
  String? localPath,
  String? sourcePath,
}) {
  return Track(
    id: id,
    hash: 'hash-$id',
    title: 'Song $id',
    artist: 'Artist',
    albumArtist: 'Artist',
    album: 'Album',
    duration: const Duration(minutes: 3),
    format: 'mp3',
    fileSize: 4096,
    artworkPath: artworkPath,
    localPath: localPath,
    sourcePath: sourcePath,
    dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
    lastModified: DateTime.fromMillisecondsSinceEpoch(2000),
  );
}

const _anchor = 'MusicSync/music_sync_mobile';
const _oldRoot =
    '/var/mobile/Containers/Data/Application/AAAA-1111/Library/Application Support/$_anchor';
const _newRoot =
    '/var/mobile/Containers/Data/Application/BBBB-2222/Library/Application Support/$_anchor';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.openInMemory());
  tearDown(() => db.dispose());

  int repair() => db.repairStoragePaths(root: _newRoot, anchor: _anchor);

  test('re-points artwork and downloads at the new container', () {
    db.upsertTracks([
      _track(
        id: 't1',
        artworkPath: '$_oldRoot/artwork/plugin-abc-123.img',
        localPath: '$_oldRoot/audio/t1.m4a',
      ),
    ]);

    expect(repair(), 2);

    final track = db.tracksByIds(['t1'])['t1']!;
    expect(track.artworkPath, '$_newRoot/artwork/plugin-abc-123.img');
    expect(track.localPath, '$_newRoot/audio/t1.m4a');
  });

  test('leaves a path that is already correct alone', () {
    db.upsertTracks([
      _track(id: 't1', artworkPath: '$_newRoot/artwork/cover.img'),
    ]);

    expect(repair(), 0);
    expect(
      db.tracksByIds(['t1'])['t1']!.artworkPath,
      '$_newRoot/artwork/cover.img',
    );
  });

  test('never touches source_path, which is not ours to move', () {
    // The desktop's own music folder. It has no anchor in it, and rewriting one
    // would point the library at a file that was never there.
    db.upsertTracks([
      _track(id: 't1', sourcePath: '/Users/someone/Music/Album/01 Song.mp3'),
    ]);

    expect(repair(), 0);
    expect(
      db.tracksByIds(['t1'])['t1']!.sourcePath,
      '/Users/someone/Music/Album/01 Song.mp3',
    );
  });

  test('is a no-op the second time, so a repeated launch costs nothing', () {
    db.upsertTracks([
      _track(id: 't1', artworkPath: '$_oldRoot/artwork/cover.img'),
    ]);

    expect(repair(), 1);
    expect(repair(), 0);
  });

  test('carries a track edit\'s own artwork across too', () {
    db.upsertTracks([_track(id: 't1')]);
    db.saveEdit(
      TrackEdit(hash: 'hash-t1', artworkPath: '$_oldRoot/artwork/chosen.img'),
    );

    expect(repair(), 1);
    expect(
      db.tracksByIds(['t1'])['t1']!.artworkPath,
      '$_newRoot/artwork/chosen.img',
    );
  });

  test('finds every row sharing one cover, which is how an album repairs', () {
    const cover = '$_newRoot/artwork/album-key.img';
    db.upsertTracks([
      _track(id: 't1', artworkPath: cover),
      _track(id: 't2', artworkPath: cover),
      _track(id: 't3', artworkPath: '$_newRoot/artwork/other.img'),
    ]);

    expect(
      db.tracksWithArtwork(cover).map((track) => track.id).toSet(),
      {'t1', 't2'},
    );
  });
}
