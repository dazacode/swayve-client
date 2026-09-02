import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/audio/audio_quality.dart';
import 'package:music_sync/core/models/collections.dart';
import 'package:music_sync/core/models/track.dart';

/// What an album is called and what it counts as, once it is nothing more
/// than a pile of tracks with the same key.
void main() {
  Track track(
    String id, {
    String title = 'Untitled Track',
    String artist = 'Unknown Artist',
    String album = 'Unknown Album',
    String? albumArtist,
    int? trackNumber,
  }) {
    return Track(
      id: id,
      hash: 'hash-$id',
      title: title,
      artist: artist,
      albumArtist: albumArtist ?? artist,
      album: album,
      trackNumber: trackNumber,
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

  group('ReleaseType.forTrackCount', () {
    test('1 to 3 tracks is a single', () {
      expect(ReleaseType.forTrackCount(1), ReleaseType.single);
      expect(ReleaseType.forTrackCount(3), ReleaseType.single);
    });

    test('4 to 6 tracks is an EP', () {
      expect(ReleaseType.forTrackCount(4), ReleaseType.ep);
      expect(ReleaseType.forTrackCount(6), ReleaseType.ep);
    });

    test('7 or more tracks is an album', () {
      expect(ReleaseType.forTrackCount(7), ReleaseType.album);
      expect(ReleaseType.forTrackCount(15), ReleaseType.album);
    });
  });

  group('Album.displayName', () {
    test('a lone untagged track shows its own title, not "Unknown Album"', () {
      final albums = groupIntoAlbums([
        track('t1', title: 'Ghost Take', artist: 'Some Artist'),
      ]);

      expect(albums, hasLength(1));
      expect(albums.single.name, 'Unknown Album');
      expect(albums.single.displayName, 'Ghost Take');
      expect(albums.single.releaseType, ReleaseType.single);
    });

    test('several untagged tracks sharing an artist show the lead track, '
        'not the placeholder', () {
      final albums = groupIntoAlbums([
        track('t1', title: 'Song A', artist: 'Some Artist', trackNumber: 1),
        track('t2', title: 'Song B', artist: 'Some Artist', trackNumber: 2),
        track('t3', title: 'Song C', artist: 'Some Artist', trackNumber: 3),
      ]);

      expect(albums, hasLength(1));
      expect(albums.single.name, 'Unknown Album');
      expect(albums.single.displayName, 'Song A');
      expect(albums.single.releaseType, ReleaseType.single);
    });

    test('a named album keeps its own name regardless of size', () {
      final albums = groupIntoAlbums([
        track('t1', album: 'Real Record', artist: 'A', trackNumber: 1),
        track('t2', album: 'Real Record', artist: 'A', trackNumber: 2),
      ]);

      expect(albums.single.displayName, 'Real Record');
      expect(albums.single.releaseType, ReleaseType.single);
    });
  });

  /// A plugin that credits nobody says so, and the app has to survive it.
  ///
  /// A service files plenty of things under no artist at all — a remix, a
  /// live take, an upload somebody never filled the fields in for. Those
  /// arrive with an empty name rather than an invented one, and the question
  /// these answer is what the library does with them.
  group('a song nothing credited', () {
    test('gets no artist page rather than a blank one', () {
      final artists = groupIntoArtists([
        track('t1', title: 'Nightdrive', artist: '', albumArtist: ''),
        track('t2', title: 'Harbour', artist: 'Halo Sun'),
      ]);

      expect(
        artists.map((a) => a.name),
        ['Halo Sun'],
        reason:
            'An empty name is not an artist whose name is blank. Bucketed, '
            'every uncredited song in the library lands in one nameless '
            'artist -- a row with nothing written on it, and a heading that '
            'sorts above the As because the empty string does.',
      );
    });

    test('still keeps its place in an album', () {
      final albums = groupIntoAlbums([
        track(
          't1',
          title: 'Nightdrive',
          artist: '',
          albumArtist: '',
          album: 'Long Way Home',
          trackNumber: 1,
        ),
        track(
          't2',
          title: 'Harbour',
          artist: '',
          albumArtist: '',
          album: 'Long Way Home',
          trackNumber: 2,
        ),
      ]);

      expect(
        albums.single.tracks,
        hasLength(2),
        reason:
            'Having no artist page is not the same as being dropped from '
            'the library.',
      );
      expect(albums.single.name, 'Long Way Home');
    });

    test('and an album it named borrows the lead track, not a placeholder', () {
      final albums = groupIntoAlbums([
        track(
          't1',
          title: 'Nightdrive',
          artist: '',
          albumArtist: '',
          album: '',
        ),
      ]);

      expect(albums.single.isUnnamed, isTrue);
      expect(albums.single.displayName, 'Nightdrive');
    });
  });

  /// A plugin track's count is only as complete as what this app has
  /// happened to ask that plugin about so far — unlike a scanned folder,
  /// where every file that names a record really is in [Track], and count
  /// is worth reading a release type from.
  group('a plugin release counted from what has been seen so far', () {
    Track pluginTrack(
      String id, {
      String title = 'Untitled Track',
      String artist = 'Some Artist',
      String album = '',
      String? albumId,
      int? trackNumber,
    }) => track(
      id,
      title: title,
      artist: artist,
      album: album,
      trackNumber: trackNumber,
    ).copyWith(mediaId: 'media-$id', albumId: albumId);

    test('one search result naming an album is not called a "Single" on that '
        'evidence', () {
      final albums = groupIntoAlbums([
        pluginTrack('t1', title: 'Lead Single', album: 'Long Way Home'),
      ]);

      expect(albums.single.displayName, 'Long Way Home');
      expect(
        albums.single.releaseType,
        isNull,
        reason:
            'One track fetched from a named album says nothing about '
            'how many songs that album actually has.',
      );
    });

    test('several results sharing the same named album still cannot be '
        'trusted as the whole record', () {
      final albums = groupIntoAlbums([
        pluginTrack('t1', title: 'Song A', album: 'Long Way Home', artist: 'X'),
        pluginTrack('t2', title: 'Song B', album: 'Long Way Home', artist: 'X'),
      ]);

      expect(albums, hasLength(1), reason: 'They do group together.');
      expect(
        albums.single.releaseType,
        isNull,
        reason:
            'Grouped is not the same as complete — a service can still '
            'hold songs of this record this app has never asked about.',
      );
    });

    test(
      'a release opened by its confirmed id is trusted like a local scan',
      () {
        final albums = groupIntoAlbums([
          pluginTrack(
            't1',
            title: 'Only Track',
            album: 'An EP',
            albumId: 'rel-1',
          ),
        ]);

        expect(
          albums.single.releaseType,
          ReleaseType.single,
          reason:
              'A release fetched whole by its own id really did answer '
              'with everything it has — the count means what it says.',
        );
      },
    );

    test('a track naming no album at all keeps its plain single reading', () {
      final albums = groupIntoAlbums([
        pluginTrack('t1', title: 'A Loose Upload'),
      ]);

      expect(
        albums.single.releaseType,
        ReleaseType.single,
        reason:
            'Nothing was undercounted here — this track named no '
            'record for there to be more songs of.',
      );
    });
  });
}
