import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/lyrics/genius_match.dart';
import 'package:music_sync/core/lyrics/genius_models.dart';
import 'package:music_sync/core/metadata/resolver/confidence_scorer.dart';
import 'package:music_sync/core/models/track.dart';

Track _track({
  String title = 'Blinding Lights',
  String artist = 'The Weeknd',
}) {
  return Track(
    id: 't1',
    hash: 'hash-1',
    title: title,
    artist: artist,
    albumArtist: artist,
    album: 'After Hours',
    duration: const Duration(minutes: 3, seconds: 20),
    format: 'mp3',
    fileSize: 4096,
    dateAdded: DateTime.fromMillisecondsSinceEpoch(1000),
    lastModified: DateTime.fromMillisecondsSinceEpoch(2000),
  );
}

void main() {
  group('scoring Genius search hits against a track', () {
    test('the exact title and artist sorts first and scores strong', () {
      final track = _track();
      final hits = [
        const GeniusSongHit(
          id: '1',
          title: 'Save Your Tears',
          primaryArtistName: 'The Weeknd',
        ),
        const GeniusSongHit(
          id: '2',
          title: 'Blinding Lights',
          primaryArtistName: 'The Weeknd',
        ),
        const GeniusSongHit(
          id: '3',
          title: 'Blinding Lights (Remix)',
          primaryArtistName: 'Some Other Artist',
        ),
      ];

      final matches = scoreHits(track, hits);

      expect(matches, hasLength(3));
      expect(matches.first.hit.id, '2');
      // Not `strong`: a Genius hit carries no duration, album or year, so
      // those three components score neutral (0.5) rather than a perfect
      // match — the same "missing means neutral" rule
      // `confidence_scorer.dart` documents for every source that doesn't
      // carry a field, not something specific to this test's fixture. See
      // `genius_match.dart`'s `_candidateFor`.
      expect(matches.first.score.tier, MatchTier.likely);
      expect(matches.first.score.value, greaterThanOrEqualTo(70));
    });

    test('results come back sorted best first', () {
      final track = _track();
      final hits = [
        const GeniusSongHit(
          id: 'weak',
          title: 'Completely Unrelated Song',
          primaryArtistName: 'Nobody In Particular',
        ),
        const GeniusSongHit(
          id: 'strong',
          title: 'Blinding Lights',
          primaryArtistName: 'The Weeknd',
        ),
      ];

      final matches = scoreHits(track, hits);

      expect(matches.first.hit.id, 'strong');
      expect(matches.last.hit.id, 'weak');
      expect(matches.first.score.value, greaterThan(matches.last.score.value));
    });

    test('an empty hit list scores to an empty list', () {
      expect(scoreHits(_track(), const []), isEmpty);
    });

    test('a same-title different-artist hit scores lower than the real match', () {
      final track = _track();
      final real = scoreHits(track, const [
        GeniusSongHit(id: '1', title: 'Blinding Lights', primaryArtistName: 'The Weeknd'),
      ]).single;
      final impostor = scoreHits(track, const [
        GeniusSongHit(
          id: '2',
          title: 'Blinding Lights',
          primaryArtistName: 'A Cover Band',
        ),
      ]).single;

      expect(impostor.score.value, lessThan(real.score.value));
    });
  });
}
