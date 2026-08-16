import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_cover_art.dart';
import 'package:music_sync/core/plugins/plugin_track_mapper.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_plugin.dart';

/// Uploads, told apart from releases, and what each one gets for a cover.
///
/// A music service has two catalogues behind one search box. One holds licensed
/// releases — an album, a sleeve, a credit behind every row. The other holds
/// what people uploaded, which is where the remix, the demo, the live take and
/// the unreleased track live, very often as the only copy anywhere.
///
/// Both belong in a search. Mixed into one list the second buries the first
/// under nine covers of it; dropped altogether, the app tells somebody a song
/// they can hear right now does not exist. So both are kept and the difference
/// is carried all the way from the provider to the screen, which is what these
/// are about.
void main() {
  const pluginId = 'app.example.plugins.fake';
  final seenAt = DateTime(2026, 8, 15, 12);

  Track map(SwayveTrack source) =>
      pluginTrackToTrack(source, pluginId: pluginId, seenAt: seenAt);

  group('a provider that draws the distinction is believed', () {
    test('an upload arrives as one', () {
      final track = map(
        fakePluginTrack(
          pluginId: pluginId,
          value: 'aB3dE5fG7hJ',
          title: 'Nightdrive (unreleased demo)',
          album: null,
          kind: SwayveTrackKind.video,
        ),
      );

      expect(track.isVideo, isTrue);
    });

    test('a catalogue song arrives as one', () {
      final track = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'));

      expect(track.isVideo, isFalse);
    });

    test('a provider that draws no distinction files ordinary music', () {
      // `SwayveTrackKind` defaults to `song`, which claims nothing beyond "a
      // recording". A source with one catalogue has exactly that, and must not
      // have every row it publishes read as an upload.
      const bare = SwayveTrack(
        id: SwayveMediaId(pluginId, 'xyz789'),
        title: 'Untitled',
      );

      expect(map(bare).isVideo, isFalse);
    });
  });

  group('which releases are worth a cover lookup', () {
    Track release(String albumId, {String album = 'Long Way Home'}) => map(
      fakePluginTrack(
        pluginId: pluginId,
        value: 'v-$albumId-${album.hashCode}',
        album: album,
        albumId: albumId,
      ),
    );

    test('one lookup per release, not one per song', () {
      final requests = coverRequestsFor([
        release('MPREb_9nqEki4ZLqI'),
        release('MPREb_9nqEki4ZLqI'),
        release('MPREb_9nqEki4ZLqI'),
      ]);

      expect(
        requests,
        hasLength(1),
        reason: 'The twelve tracks of a record share a sleeve, and MusicBrainz '
            'asks for one request a second — so asking per song would spend '
            'twelve seconds of somebody else\'s rate limit fetching the same '
            'image twelve times.',
      );
      expect(requests.single.album, 'Long Way Home');
    });

    test('an upload is not looked up at all', () {
      final upload = map(
        fakePluginTrack(
          pluginId: pluginId,
          value: 'aB3dE5fG7hJ',
          album: null,
          kind: SwayveTrackKind.video,
        ),
      );

      expect(
        coverRequestsFor([upload]),
        isEmpty,
        reason: 'A lookup needs something to look up. An upload has a title '
            'somebody typed, no album and no credit — a search built out of '
            'that returns a confident wrong answer rather than nothing.',
      );
    });

    test('a song whose release was never identified is not looked up', () {
      final searched = map(
        fakePluginTrack(pluginId: pluginId, value: 'abc123'),
      );

      expect(
        searched.albumId,
        isNull,
        reason: 'A search result names the album it came from but does not '
            'always identify it. The id arrives when somebody opens the '
            'release and the source is asked for it properly.',
      );
      expect(coverRequestsFor([searched]), isEmpty);
    });

    test('two different releases are two lookups', () {
      final requests = coverRequestsFor([
        release('MPREb_9nqEki4ZLqI'),
        release('MPREc_2xTfLm8Qp', album: 'Harbour Lights'),
      ]);

      expect(requests, hasLength(2));
      expect(
        requests.map((CoverRequest r) => r.album),
        containsAll(<String>['Long Way Home', 'Harbour Lights']),
      );
    });
  });
}
