import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/metadata/musicbrainz.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_cover_art.dart';

/// [applyReleaseMetadata] is the part of the metadata upgrade that decides
/// what to write, kept separate from the network lookup so it can be tested
/// without one — the throttle, the retries and the disk cache all live in
/// [PluginCoverArt] itself and are exercised by [PluginCoverArt.disabled]
/// elsewhere.
///
/// The rule under test throughout is the one the cover swap already lives by:
/// only ever offer a better answer, never blank out or degrade a field
/// MusicBrainz has no opinion on.
void main() {
  Track track(
    String id, {
    String title = 'a track',
    String artist = 'a plugin artist',
    String albumArtist = 'a plugin album artist',
    String album = 'a plugin album',
    int? trackNumber,
    int? discNumber,
    int? year,
  }) =>
      Track(
        id: id,
        hash: 'h$id',
        title: title,
        artist: artist,
        albumArtist: albumArtist,
        album: album,
        trackNumber: trackNumber,
        discNumber: discNumber,
        year: year,
        duration: const Duration(minutes: 3),
        format: 'aac',
        fileSize: 4096,
        dateAdded: DateTime(2026),
        lastModified: DateTime(2026),
        mediaId: 'swayve://plugin/$id',
      );

  ReleaseTrack song(
    int position, {
    required String title,
    String artist = 'The Real Artist',
    int? discNumber,
  }) =>
      ReleaseTrack(position: position, title: title, artist: artist, discNumber: discNumber);

  ReleaseMatch release({
    String title = 'The Real Album',
    String artist = 'The Real Artist',
    int? year,
    List<ReleaseTrack> tracks = const [],
  }) =>
      ReleaseMatch(
        id: 'release-1',
        title: title,
        artist: artist,
        score: 100,
        year: year,
        tracks: tracks,
      );

  group('album-level facts apply to every track', () {
    test('title, artist and year land on every track of the release', () {
      final tracks = [
        track('a', album: 'Sloppy Title', albumArtist: 'sloppy artist'),
        track('b', album: 'Sloppy Title', albumArtist: 'sloppy artist'),
      ];
      final result = applyReleaseMetadata(
        tracks,
        release(title: 'The Real Album', artist: 'The Real Artist', year: 1979),
      );

      expect(result, hasLength(2));
      for (final row in result) {
        expect(row.album, 'The Real Album');
        expect(row.albumArtist, 'The Real Artist');
        expect(row.year, 1979);
      }
    });

    test('a release with no year leaves the year alone', () {
      final tracks = [track('a', year: 2004)];
      final result = applyReleaseMetadata(tracks, release());

      // Album/artist still upgrade even though the year does not, but the
      // year must survive untouched.
      expect(result, hasLength(1));
      expect(result.single.year, 2004);
    });
  });

  group('track-level facts only reach the track the release can name', () {
    test('title and artist land on the matching position', () {
      final tracks = [
        track('a', title: 'track one', trackNumber: 1),
        track('b', title: 'track two', trackNumber: 2),
      ];
      final result = applyReleaseMetadata(
        tracks,
        release(tracks: [
          song(1, title: 'Opener'),
          song(2, title: 'Closer'),
        ]),
      );

      final byId = {for (final row in result) row.id: row};
      expect(byId['a']!.title, 'Opener');
      expect(byId['a']!.artist, 'The Real Artist');
      expect(byId['b']!.title, 'Closer');
    });

    test('a track with no track number of its own is left alone', () {
      // Plenty of plugin sources never publish one — nothing to join on, so
      // nothing is guessed.
      final tracks = [track('a', title: 'mystery track', trackNumber: null)];
      final result = applyReleaseMetadata(
        tracks,
        release(tracks: [song(1, title: 'Opener')]),
      );

      // Album-level facts still apply (album/artist differ from the fixture
      // defaults), but never the title.
      final row = result.singleWhere((t) => t.id == 'a');
      expect(row.title, 'mystery track');
    });

    test('a position this release does not list is left alone', () {
      final tracks = [track('a', title: 'bonus track', trackNumber: 99)];
      final result = applyReleaseMetadata(
        tracks,
        release(tracks: [song(1, title: 'Opener')]),
      );

      final row = result.singleWhere((t) => t.id == 'a');
      expect(row.title, 'bonus track');
    });

    test('a multi-disc release refuses to guess a track\'s disc', () {
      final tracks = [
        track('a', title: 'ambiguous', trackNumber: 1, discNumber: null),
      ];
      final result = applyReleaseMetadata(
        tracks,
        release(tracks: [
          song(1, title: 'Disc one, track one', discNumber: 1),
          song(1, title: 'Disc two, track one', discNumber: 2),
        ]),
      );

      // Both discs have a track one; a plugin track with no disc of its own
      // cannot say which it is, so the title must not be guessed.
      final row = result.singleWhere((t) => t.id == 'a');
      expect(row.title, 'ambiguous');
    });

    test('a multi-disc release still matches a track that states its disc',
        () {
      final tracks = [
        track('a', title: 'x', trackNumber: 1, discNumber: 2),
      ];
      final result = applyReleaseMetadata(
        tracks,
        release(tracks: [
          song(1, title: 'Disc one, track one', discNumber: 1),
          song(1, title: 'Disc two, track one', discNumber: 2),
        ]),
      );

      final row = result.singleWhere((t) => t.id == 'a');
      expect(row.title, 'Disc two, track one');
    });
  });

  group('never blank, never degrade', () {
    test(
        'the MusicBrainz client\'s own "no title"/"no artist" placeholders '
        'are not written', () {
      final tracks = [
        track('a', album: 'A Real Album', albumArtist: 'A Real Artist'),
      ];
      // A release JSON with neither a title nor an artist-credit — the client
      // fills in its own fallback words for these, which must not be mistaken
      // for a real MusicBrainz answer.
      final result = applyReleaseMetadata(
        tracks,
        release(title: 'Untitled', artist: 'Unknown artist'),
      );

      expect(result, isEmpty);
    });

    test('an empty artist credit on a track is not written', () {
      final tracks = [
        track('a', title: 'track one', artist: 'the plugin\'s artist', trackNumber: 1),
      ];
      final result = applyReleaseMetadata(
        tracks,
        release(tracks: [song(1, title: 'Opener', artist: '')]),
      );

      final row = result.singleWhere((t) => t.id == 'a');
      // The title still upgrades...
      expect(row.title, 'Opener');
      // ...but the artist, which MusicBrainz had nothing to say about, does
      // not get blanked.
      expect(row.artist, "the plugin's artist");
    });

    test('a track already exactly matching the release is not returned', () {
      final tracks = [
        track(
          'a',
          title: 'Opener',
          artist: 'The Real Artist',
          album: 'The Real Album',
          albumArtist: 'The Real Artist',
          trackNumber: 1,
          year: 1979,
        ),
      ];
      final result = applyReleaseMetadata(
        tracks,
        release(year: 1979, tracks: [song(1, title: 'Opener')]),
      );

      expect(result, isEmpty, reason: 'nothing to upsert when nothing changed');
    });
  });
}
