import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/lyrics/lrclib_client.dart';
import 'package:music_sync/core/lyrics/lrclib_match.dart';
import 'package:music_sync/core/metadata/resolver/confidence_scorer.dart';
import 'package:music_sync/core/models/track.dart';

Track _track({
  String title = 'Blinding Lights',
  String artist = 'The Weeknd',
  String album = 'After Hours',
  Duration duration = const Duration(minutes: 3, seconds: 20),
}) {
  return Track(
    id: 't1',
    hash: 'hash-1',
    title: title,
    artist: artist,
    albumArtist: artist,
    album: album,
    duration: duration,
    format: 'mp3',
    fileSize: 4096,
    dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
    lastModified: DateTime.fromMillisecondsSinceEpoch(2000),
  );
}

void main() {
  group('scoring LRCLIB search hits against a track', () {
    test('the exact title, artist and duration scores strong', () {
      final track = _track();
      final matches = scoreLrclibHits(track, const [
        LrclibSearchResult(
          id: 1,
          trackName: 'Blinding Lights',
          artistName: 'The Weeknd',
          albumName: 'After Hours',
          durationSeconds: 200,
          syncedLyrics: '[00:01.00]la la la',
        ),
      ]);

      expect(matches, hasLength(1));
      // Unlike a Genius hit, LRCLIB carries a real duration and album, so an
      // exact match here clears every component — this is the case
      // `genius_match_test.dart`'s own "not strong" note explains a Genius
      // hit can never reach.
      expect(matches.single.score.tier, MatchTier.strong);
    });

    test('an instrumental result is dropped before scoring', () {
      final track = _track();
      final matches = scoreLrclibHits(track, const [
        LrclibSearchResult(
          id: 1,
          trackName: 'Blinding Lights',
          artistName: 'The Weeknd',
          instrumental: true,
        ),
      ]);

      expect(matches, isEmpty);
    });

    // Regression: `LrclibClient.get`'s exact lookup 404s for a Japanese
    // track whose local tags don't mirror LRCLIB's own stored strings
    // byte for byte, even though LRCLIB's fuzzy search — the index this
    // scores against — genuinely has it.
    test(
      'a differently-tagged real match still scores well against the search fallback',
      () {
        final track = _track(
          title: 'この世界に生まれたわけ',
          artist: 'FUNKY MONKEY BABYS',
          album: 'FUNKY MONKEY BABYS 10th Anniversary "COMPLETE BEST"',
          duration: const Duration(minutes: 5, seconds: 56),
        );
        final matches = scoreLrclibHits(track, const [
          LrclibSearchResult(
            id: 42,
            trackName: 'この世界に生まれたわけ',
            artistName: 'FUNKY MONKEY BABYS',
            albumName: 'FUNKY MONKEY BABYS 10th Anniversary "COMPLETE BEST"',
            durationSeconds: 356,
            syncedLyrics: '[00:01.00]lyrics here',
          ),
          LrclibSearchResult(
            id: 43,
            trackName: 'Completely Unrelated Song',
            artistName: 'Nobody In Particular',
            durationSeconds: 180,
            plainLyrics: 'unrelated',
          ),
        ]);

        expect(matches.first.result.id, 42);
        expect(matches.first.score.tier, MatchTier.strong);
      },
    );

    test('results with no lyrics at all still score, but asTrack is null', () {
      const bare = LrclibSearchResult(
        id: 1,
        trackName: 'Blinding Lights',
        artistName: 'The Weeknd',
      );
      final matches = scoreLrclibHits(_track(), [bare]);

      expect(matches, hasLength(1));
      expect(matches.single.result.asTrack, isNull);
    });

    test('an empty hit list scores to an empty list', () {
      expect(scoreLrclibHits(_track(), const []), isEmpty);
    });
  });
}
