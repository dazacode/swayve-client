import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/utils/formatting.dart';

/// Running a handful of facts together when some of them are missing.
///
/// A subtitle is the app's most common sentence — an artist, where the song
/// is, whether it can be played — and a plugin's catalogue supplies some of
/// those and not others. What is being protected here is the seam: an absent
/// fact has to take its separator with it, or the row shows punctuation with
/// nothing to punctuate and reads as a bug rather than as a gap.
void main() {
  group('joinParts', () {
    test('runs the facts together in order', () {
      expect(
        joinParts(['Halo Sun', 'On this iPhone']),
        'Halo Sun · On this iPhone',
      );
    });

    test('a missing fact takes its separator with it', () {
      expect(
        joinParts(['', 'Offline']),
        'Offline',
        reason: 'A leading " · Offline" is the debris this exists to stop.',
      );
      expect(joinParts(['Halo Sun', null]), 'Halo Sun');
      expect(joinParts(['Halo Sun', '   ']), 'Halo Sun');
    });

    test('nothing to say is said as nothing', () {
      expect(joinParts(<String?>[]), '');
      expect(joinParts([null, '', '  ']), '');
    });

    test(
      'the separator is the caller\'s, because a label is not a subtitle',
      () {
        expect(
          joinParts(['Nightdrive', 'Halo Sun'], separator: ', '),
          'Nightdrive, Halo Sun',
        );
        expect(joinParts(['Nightdrive', ''], separator: ', '), 'Nightdrive');
      },
    );

    test('a present fact is untouched, down to the byte', () {
      // The whole change is invisible when nothing is missing, which is the
      // overwhelming majority of a library.
      expect(
        joinParts(['Nightdrive', 'Halo Sun', 'Explicit'], separator: ', '),
        'Nightdrive, Halo Sun, Explicit',
      );
    });
  });
}
