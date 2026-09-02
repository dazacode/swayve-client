import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/metadata/resolver/candidate_merge.dart';
import 'package:music_sync/core/metadata/resolver/metadata_candidate.dart';

/// §11: merge candidates that clearly agree, leave the rest apart.
void main() {
  MetadataCandidate candidate(
    String sourceId,
    String title, {
    String artist = 'Sultan + Shepard',
    Duration? duration,
  }) => MetadataCandidate(
    sourceId: sourceId,
    title: title,
    artists: [artist],
    duration: duration,
  );

  test('two sources agreeing on the same recording merge into one', () {
    final merged = mergeCandidates([
      candidate(
        'musicbrainz',
        'Bloom',
        duration: const Duration(minutes: 3, seconds: 42),
      ),
      candidate(
        'local',
        'Bloom',
        duration: const Duration(minutes: 3, seconds: 43),
      ),
    ]);

    expect(merged, hasLength(1));
    expect(merged.single.sourceIds, unorderedEquals(['musicbrainz', 'local']));
  });

  test(
    'a plain title and an extended mix stay separate (§11: uncertain -> apart)',
    () {
      final merged = mergeCandidates([
        candidate(
          'musicbrainz',
          'Bloom',
          duration: const Duration(minutes: 3, seconds: 42),
        ),
        candidate(
          'youtube_music',
          'Bloom (Extended Intro Mix)',
          duration: const Duration(minutes: 7, seconds: 3),
        ),
      ]);

      expect(merged, hasLength(2));
    },
  );

  test('different artists with the same title stay separate', () {
    final merged = mergeCandidates([
      candidate('musicbrainz', 'Bloom', artist: 'Sultan + Shepard'),
      candidate('local', 'Bloom', artist: 'The Paper Kites'),
    ]);

    expect(merged, hasLength(2));
  });
}
