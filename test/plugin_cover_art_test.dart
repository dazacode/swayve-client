import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_cover_art.dart';

/// Which plugin rows are worth asking MusicBrainz about, and — since one
/// regression here cost people their artist names — which are not.
///
/// [coverRequestsFor] is the whole of the decision, kept apart from the network
/// so it can be tested without one: the throttle, the retries and the disk
/// cache live in [PluginCoverArt] itself.
///
/// The rule under test is that a lookup needs something real to look up. A
/// placeholder is not a search term, it is the absence of one, and sending it
/// anyway is what put a stranger's record at the top of the results — first
/// swapping the sleeve, and then, while this file also applied the release's
/// text, renaming correctly credited songs to that stranger or to the
/// placeholder itself. The text half is gone; the guard belongs here either
/// way, because a wrong sleeve is still wrong.
void main() {
  Track track(
    String id, {
    String title = 'a track',
    String artist = 'a plugin artist',
    String albumArtist = 'a plugin album artist',
    String album = 'a plugin album',
    String? albumId = 'release-1',
    bool isVideo = false,
  }) =>
      Track(
        id: id,
        hash: 'h$id',
        title: title,
        artist: artist,
        albumArtist: albumArtist,
        album: album,
        duration: const Duration(minutes: 3),
        format: 'aac',
        fileSize: 4096,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        mediaId: 'swayve://plugin/$id',
        albumId: albumId,
        isVideo: isVideo,
      );

  group('one question per release', () {
    test('twelve songs of a record ask once, carrying the record itself', () {
      final requests = coverRequestsFor([
        track('a'),
        track('b'),
        track('c'),
      ]);

      expect(requests, hasLength(1));
      expect(requests.single.albumId, 'release-1');
      expect(requests.single.album, 'a plugin album');
      expect(requests.single.artist, 'a plugin album artist');
    });

    test('two records ask twice', () {
      final requests = coverRequestsFor([
        track('a'),
        track('b', albumId: 'release-2', album: 'another plugin album'),
      ]);

      expect(
        requests.map((r) => r.albumId),
        containsAll(['release-1', 'release-2']),
      );
      expect(requests, hasLength(2));
    });
  });

  group('nothing to look up, so nothing is asked', () {
    test('a row the service filed under no release is skipped', () {
      expect(coverRequestsFor([track('a', albumId: null)]), isEmpty);
      expect(coverRequestsFor([track('a', albumId: '')]), isEmpty);
    });

    test('a video upload is skipped', () {
      expect(coverRequestsFor([track('a', isVideo: true)]), isEmpty);
    });

    test('the mapper placeholder is not a search term', () {
      // What `plugin_track_mapper` writes when the service named no release —
      // a single, most often. MusicBrainz has real releases titled exactly
      // this and matches them at full confidence.
      expect(coverRequestsFor([track('a', album: 'Unknown album')]), isEmpty);
      // However it happens to be cased or padded on the way through.
      expect(coverRequestsFor([track('a', album: 'Unknown Album')]), isEmpty);
      expect(coverRequestsFor([track('a', album: '  unknown album ')]), isEmpty);
      expect(coverRequestsFor([track('a', album: '   ')]), isEmpty);
    });

    test('a real album that merely mentions the word is still asked about', () {
      final requests = coverRequestsFor([
        track('a', album: 'Songs from an Unknown Album'),
      ]);
      expect(requests, hasLength(1));
    });
  });
}
