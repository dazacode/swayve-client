import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_track_mapper.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_plugin.dart';

/// Uploads, told apart from releases.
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
}
