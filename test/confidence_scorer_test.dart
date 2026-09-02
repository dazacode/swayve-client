import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/metadata/resolver/confidence_scorer.dart';
import 'package:music_sync/core/metadata/resolver/metadata_candidate.dart';
import 'package:music_sync/core/metadata/resolver/metadata_query.dart';

/// §9's weighting, and §10's duration example: title similarity alone would
/// call "Bloom", "Bloom (Extended Mix)" and "Bloom (Extended Intro Mix)" the
/// same recording. Duration is what tells them apart.
void main() {
  MetadataCandidate candidate({
    required String title,
    String artist = 'Sultan + Shepard',
    Duration? duration,
    String? album,
    int? year,
  }) => MetadataCandidate(
    sourceId: 'test',
    title: title,
    artists: [artist],
    duration: duration,
    album: album,
    year: year,
  );

  group('the §10 duration example', () {
    final query = MetadataQuery(
      title: 'Bloom (Extended Intro Mix)',
      artists: const ['Sultan + Shepard'],
      duration: const Duration(minutes: 7, seconds: 3),
    );

    test('the exact version and duration scores strong', () {
      final score = scoreCandidate(
        query,
        candidate(
          title: 'Bloom (Extended Intro Mix)',
          duration: const Duration(minutes: 7, seconds: 3),
        ),
      );
      expect(score.tier, MatchTier.strong);
    });

    test('the short single-mix version scores lower than the exact match', () {
      final exact = scoreCandidate(
        query,
        candidate(
          title: 'Bloom (Extended Intro Mix)',
          duration: const Duration(minutes: 7, seconds: 3),
        ),
      );
      final shortMix = scoreCandidate(
        query,
        candidate(
          title: 'Bloom',
          duration: const Duration(minutes: 3, seconds: 42),
        ),
      );
      expect(shortMix.value, lessThan(exact.value));
    });

    test(
      'a same-length different-song title does not outscore a real match',
      () {
        final unrelated = scoreCandidate(
          query,
          candidate(
            title: 'Some Other Song',
            artist: 'Somebody Else',
            duration: const Duration(minutes: 7, seconds: 3),
          ),
        );
        expect(unrelated.tier, MatchTier.weak);
      },
    );
  });

  group('artist spelling variants (§6)', () {
    test('"Sultan & Shepard" matches a query for "Sultan + Shepard"', () {
      final query = MetadataQuery(
        title: 'Bloom',
        artists: const ['Sultan + Shepard'],
      );
      final score = scoreCandidate(
        query,
        candidate(title: 'Bloom', artist: 'Sultan & Shepard'),
      );
      expect(score.breakdown.artist, greaterThan(0.8));
    });
  });

  group('exact identifiers override fuzzy scoring (§9)', () {
    test('a matching ISRC wins even with a completely different title', () {
      final query = MetadataQuery(
        title: 'Bloom',
        artists: const ['Sultan + Shepard'],
        isrc: 'US1234567890',
      );
      final score = scoreCandidate(
        query,
        MetadataCandidate(
          sourceId: 'test',
          title: 'Something Else Entirely',
          artists: const ['Nobody'],
          isrc: 'US1234567890',
        ),
      );
      expect(score.tier, MatchTier.strong);
    });
  });
}
