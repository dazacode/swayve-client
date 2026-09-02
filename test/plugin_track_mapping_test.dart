import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/plugins/plugin_track_mapper.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

import 'support/fake_plugin.dart';

/// What a plugin's answer becomes once this app has filed it.
///
/// The whole feature turns on this mapping being boring: a plugin track that
/// lands as an ordinary [Track] is one every heart, row, queue, grouping and
/// download button in the app already knows what to do with. What is *not*
/// boring is the identity — an id and a hash have to be invented for something
/// that has neither a path nor any bytes — and that is what these are about.
void main() {
  const pluginId = 'app.example.plugins.fake';
  final seenAt = DateTime(2026, 8, 15, 12);

  Track map(SwayveTrack source, {Track? existing}) => pluginTrackToTrack(
    source,
    pluginId: pluginId,
    seenAt: seenAt,
    existing: existing,
  );

  group('identity', () {
    test('the id is the media id, so it round-trips back to the plugin', () {
      final track = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'));

      expect(track.id, 'swayve://$pluginId/abc123');
      expect(track.mediaId, track.id);
      expect(SwayveMediaId.parse(track.mediaId!).value, 'abc123');
    });

    test('the same song hashes the same way every time', () {
      final first = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'));
      final second = map(
        fakePluginTrack(
          pluginId: pluginId,
          value: 'abc123',
          // Everything else different. The hash is an identity, not a
          // checksum of the metadata — a service that retitles a track must
          // not orphan the heart on it.
          title: 'Renamed',
          artist: 'Someone Else',
          album: 'A Different Record',
        ),
      );

      expect(first.hash, second.hash);
      expect(
        first.hash,
        isNotEmpty,
        reason:
            'The like overlay is keyed by hash. An empty one would file '
            'every plugin track in the library under the same like.',
      );
    });

    test('different songs, and different plugins, hash differently', () {
      final a = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'));
      final b = map(fakePluginTrack(pluginId: pluginId, value: 'xyz789'));
      final elsewhere = pluginTrackToTrack(
        fakePluginTrack(pluginId: 'app.example.plugins.other', value: 'abc123'),
        pluginId: 'app.example.plugins.other',
        seenAt: seenAt,
      );

      expect(a.hash, isNot(b.hash));
      expect(
        a.hash,
        isNot(elsewhere.hash),
        reason:
            'Two services can use the same opaque id for different songs. '
            'The plugin is part of the identity, which is why the hash is '
            'taken over the whole media-id uri.',
      );
    });

    test('the plugin is readable back off the row', () {
      final track = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'));

      expect(track.isPluginTrack, isTrue);
      expect(track.pluginId, pluginId);
      expect(track.originDeviceId, 'plugin:$pluginId');
    });

    test('a song from a disk is not mistaken for one from a plugin', () {
      final scanned = Track(
        id: 'local-1',
        hash: 'deadbeef',
        title: 'A Song',
        artist: 'An Artist',
        albumArtist: 'An Artist',
        album: 'A Record',
        duration: const Duration(minutes: 3),
        format: 'flac',
        fileSize: 1,
        dateAdded: seenAt,
        lastModified: seenAt,
      );

      expect(scanned.isPluginTrack, isFalse);
      expect(scanned.pluginId, isNull);
    });
  });

  group('what the plugin is not allowed to erase', () {
    test('a downloaded copy survives being seen again', () {
      final held = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'))
          .copyWith(
            syncState: SyncState.downloaded,
            localPath: '/audio/abc123.m4a',
            localSize: 3449447,
            format: 'm4a',
          );

      final again = map(
        fakePluginTrack(pluginId: pluginId, value: 'abc123', title: 'A Song'),
        existing: held,
      );

      expect(again.syncState, SyncState.downloaded);
      expect(again.localPath, '/audio/abc123.m4a');
      expect(again.localSize, 3449447);
      expect(
        again.isPlayableOffline,
        isTrue,
        reason:
            'Re-running a search must not describe a song you have '
            'downloaded as one you have not.',
      );
    });

    test('the cached cover and the play history survive too', () {
      final held = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'))
          .copyWith(
            artworkPath: '/artwork/plugin-abc.img',
            playCount: 7,
            lastPlayed: DateTime(2026, 8, 1),
          );

      final again = map(
        fakePluginTrack(pluginId: pluginId, value: 'abc123'),
        existing: held,
      );

      expect(again.artworkPath, '/artwork/plugin-abc.img');
      expect(again.playCount, 7);
      expect(again.lastPlayed, DateTime(2026, 8, 1));
    });

    test('the date it was first seen does not move', () {
      final first = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'));
      final later = pluginTrackToTrack(
        fakePluginTrack(pluginId: pluginId, value: 'abc123'),
        pluginId: pluginId,
        seenAt: DateTime(2026, 9, 1),
        existing: first,
      );

      expect(
        later.dateAdded,
        first.dateAdded,
        reason:
            '"Recently added" would otherwise reshuffle itself every time '
            'somebody searched.',
      );
      expect(later.lastModified, DateTime(2026, 9, 1));
    });
  });

  group('metadata', () {
    test('artists are joined in credit order', () {
      final track = map(
        SwayveTrack(
          id: SwayveMediaId(pluginId, 'abc123'),
          title: 'A Duet',
          artists: const <SwayveArtistRef>[
            SwayveArtistRef(name: 'First'),
            SwayveArtistRef(name: 'Second'),
          ],
        ),
      );

      expect(track.artist, 'First, Second');
      expect(track.albumArtist, 'First, Second');
    });

    test(
      'a track the source credited to nobody says so, and invents nothing',
      () {
        final track = map(
          SwayveTrack(id: SwayveMediaId(pluginId, 'abc123'), title: 'Untitled'),
        );

        expect(
          track.artist,
          isEmpty,
          reason:
              '"Unknown artist" is an answer, and it is one the service '
              'never gave. Stored, it stops being a gap and becomes what the '
              'row is filed under and what every screen repeats back.',
        );
        expect(track.albumArtist, isEmpty);
        expect(track.album, isEmpty);
      },
    );

    test('the provider\'s external link is carried onto the row', () {
      final track = map(
        SwayveTrack(
          id: SwayveMediaId(pluginId, 'abc123'),
          title: 'A Song',
          externalUrl: Uri.parse('https://soundcloud.com/artist/a-song'),
        ),
      );

      expect(track.sourceUrl, 'https://soundcloud.com/artist/a-song');
    });

    test('a search result with no link does not erase one already known', () {
      final existing = map(
        SwayveTrack(
          id: SwayveMediaId(pluginId, 'abc123'),
          title: 'A Song',
          externalUrl: Uri.parse('https://soundcloud.com/artist/a-song'),
        ),
      );

      final track = map(
        SwayveTrack(id: SwayveMediaId(pluginId, 'abc123'), title: 'A Song'),
        existing: existing,
      );

      expect(track.sourceUrl, 'https://soundcloud.com/artist/a-song');
    });

    test('nothing is claimed about the audio until something is fetched', () {
      final track = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'));

      expect(track.syncState, SyncState.remote);
      expect(track.fileSize, 0);
      expect(track.localSpec, isNull);
      expect(track.isPlayableOffline, isFalse);
    });
  });

  group('artwork', () {
    test('the track cover is what the host is pointed at', () {
      final track = fakePluginTrack(
        pluginId: pluginId,
        value: 'abc123',
        artwork: Uri.parse('https://img.example/cover.jpg'),
      );

      expect(
        pluginArtworkUri(track),
        Uri.parse('https://img.example/cover.jpg'),
      );
    });

    test('no cover is null rather than a guess', () {
      expect(
        pluginArtworkUri(fakePluginTrack(pluginId: pluginId, value: 'abc123')),
        isNull,
      );
    });
  });

  test('the wire format never carries a plugin id', () {
    final track = map(fakePluginTrack(pluginId: pluginId, value: 'abc123'));

    expect(
      track.toWireJson(hasArtwork: false).containsKey('mediaId'),
      isFalse,
      reason:
          'Plugin music is not the computer\'s to serve. A phone that '
          'sent it would be advertising a library the desktop cannot open.',
    );
  });
}
