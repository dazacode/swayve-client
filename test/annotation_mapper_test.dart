import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/lyrics/annotation_mapper.dart';
import 'package:music_sync/core/lyrics/genius_models.dart';
import 'package:swayve_plugin_sdk/swayve_plugin_sdk.dart';

void main() {
  const lines = [
    SwayveLyricLine(
      at: Duration(seconds: 0),
      text: "I can't feel my face when I'm with you",
    ),
    SwayveLyricLine(
      at: Duration(seconds: 5),
      text: 'But I love it, but I love it',
    ),
    SwayveLyricLine(at: Duration(seconds: 10), text: ''),
    SwayveLyricLine(
      at: Duration(seconds: 15),
      text: 'Ooh I fall in love again',
    ),
  ];

  group('mapping Genius referents onto synced lines', () {
    test('a fragment contained in a line maps to that line', () {
      final referents = [
        const GeniusReferent(
          fragment: "I can't feel my face",
          annotations: [GeniusAnnotation(bodyPlain: 'A note about numbness.')],
        ),
      ];

      final mapped = mapAnnotations(referents, lines);

      expect(mapped, hasLength(1));
      expect(mapped.single.lineIndex, 0);
      expect(mapped.single.annotation.bodyPlain, 'A note about numbness.');
    });

    test('a near match with different punctuation still finds its line', () {
      final referents = [
        const GeniusReferent(
          fragment: 'But I love it but I love it',
          annotations: [GeniusAnnotation(bodyPlain: 'Repetition note.')],
        ),
      ];

      final mapped = mapAnnotations(referents, lines);

      expect(mapped.single.lineIndex, 1);
    });

    test('a fragment with no good match anywhere is dropped', () {
      final referents = [
        const GeniusReferent(
          fragment: 'This text has nothing to do with any line here at all',
          annotations: [GeniusAnnotation(bodyPlain: 'Should never appear.')],
        ),
      ];

      final mapped = mapAnnotations(referents, lines);

      expect(mapped, isEmpty);
    });

    test('a referent with multiple annotations flattens to one entry each', () {
      final referents = [
        const GeniusReferent(
          fragment: 'Ooh I fall in love again',
          annotations: [
            GeniusAnnotation(bodyPlain: 'First note.'),
            GeniusAnnotation(bodyPlain: 'Second note.'),
          ],
        ),
      ];

      final mapped = mapAnnotations(referents, lines);

      expect(mapped, hasLength(2));
      expect(mapped.every((m) => m.lineIndex == 3), isTrue);
      expect(mapped.map((m) => m.annotation.bodyPlain), [
        'First note.',
        'Second note.',
      ]);
    });

    test('an empty fragment is skipped rather than matched to anything', () {
      final referents = [
        const GeniusReferent(
          fragment: '   ',
          annotations: [GeniusAnnotation(bodyPlain: 'Should be dropped.')],
        ),
      ];

      expect(mapAnnotations(referents, lines), isEmpty);
    });
  });
}
