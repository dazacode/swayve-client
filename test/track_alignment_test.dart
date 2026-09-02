import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/models/track.dart';
import 'package:music_sync/core/metadata/musicbrainz.dart';
import 'package:music_sync/desktop/metadata/track_alignment.dart';

/// Which file is which song.
///
/// The old pairing sorted our tracks by their own track numbers and then handed
/// `ours[i]` the title of `theirs[i]`. That is circular on exactly the library
/// this feature exists for: a rip that lost its titles lost its numbering in
/// the same accident, so the code sorted by the metadata it was about to
/// replace and trusted the result.
///
/// These are the cases it got wrong silently. Every one of them ends with
/// somebody's songs carrying each other's names and the interface reporting
/// success.
void main() {
  Track file(
    String id, {
    required String title,
    required Duration duration,
    int? trackNumber,
    int? discNumber,
  }) => Track(
    id: id,
    hash: 'h$id',
    title: title,
    artist: 'The Band',
    albumArtist: 'The Band',
    album: 'The Record',
    trackNumber: trackNumber,
    discNumber: discNumber,
    duration: duration,
    format: 'flac',
    fileSize: 4096,
    dateAdded: DateTime(2026),
    lastModified: DateTime(2026),
  );

  ReleaseTrack song(
    int position,
    String title, {
    Duration? length,
    int? discNumber,
  }) => ReleaseTrack(
    position: position,
    title: title,
    artist: 'The Band',
    discNumber: discNumber,
    lengthMs: length?.inMilliseconds,
  );

  group('the file decides, not its position', () {
    test('files in the wrong order are matched by length', () {
      // The case that motivated all of this: the tags are junk, so the order
      // they impose is junk. Only the audio knows anything.
      final ours = [
        file('a', title: '03_track03', duration: const Duration(seconds: 240)),
        file('b', title: '01_track01', duration: const Duration(seconds: 125)),
        file('c', title: '02_track02', duration: const Duration(seconds: 331)),
      ];
      final theirs = [
        song(1, 'Opener', length: const Duration(seconds: 125)),
        song(2, 'The Long One', length: const Duration(seconds: 331)),
        song(3, 'Closer', length: const Duration(seconds: 240)),
      ];

      final result = alignTracks(ours, theirs);

      expect(result.confidence, AlignmentConfidence.certain);
      expect(titleFor(result, 'a'), 'Closer');
      expect(titleFor(result, 'b'), 'Opener');
      expect(titleFor(result, 'c'), 'The Long One');
    });

    test('a rip missing a track does not rename everything after the gap', () {
      // The quiet disaster. Five files, six songs: positional pairing gave file
      // four the name of song four when it is really song five, and so on down
      // the record, with nothing anywhere saying so.
      final ours = [
        file('a', title: 'x', duration: const Duration(seconds: 100)),
        file('b', title: 'x', duration: const Duration(seconds: 200)),
        // Song three is missing from the library.
        file('d', title: 'x', duration: const Duration(seconds: 400)),
        file('e', title: 'x', duration: const Duration(seconds: 500)),
      ];
      final theirs = [
        song(1, 'One', length: const Duration(seconds: 100)),
        song(2, 'Two', length: const Duration(seconds: 200)),
        song(3, 'Three', length: const Duration(seconds: 300)),
        song(4, 'Four', length: const Duration(seconds: 400)),
        song(5, 'Five', length: const Duration(seconds: 500)),
      ];

      final result = alignTracks(ours, theirs);

      expect(titleFor(result, 'd'), 'Four');
      expect(titleFor(result, 'e'), 'Five');
      expect(result.unmatchedReleaseTracks.single.title, 'Three');
      expect(
        result.confidence,
        AlignmentConfidence.unsure,
        reason: 'a song on the release with no file here is worth saying',
      );
      expect(result.summary, contains('no file'));
    });

    test('a bonus track nobody has is left unmatched, not forced', () {
      final ours = [
        file('a', title: 'x', duration: const Duration(seconds: 100)),
        file('b', title: 'x', duration: const Duration(seconds: 200)),
      ];
      final theirs = [
        song(1, 'One', length: const Duration(seconds: 100)),
        song(2, 'Two', length: const Duration(seconds: 200)),
        song(3, 'Bonus', length: const Duration(seconds: 900)),
      ];

      final result = alignTracks(ours, theirs);
      expect(titleFor(result, 'a'), 'One');
      expect(titleFor(result, 'b'), 'Two');
      expect(result.unmatchedReleaseTracks.single.title, 'Bonus');
    });

    test('a file belonging to no song on this release keeps its title', () {
      final ours = [
        file('a', title: 'x', duration: const Duration(seconds: 100)),
        file(
          'stray',
          title: 'Something Else',
          duration: const Duration(seconds: 999),
        ),
      ];
      final theirs = [song(1, 'One', length: const Duration(seconds: 100))];

      final result = alignTracks(ours, theirs);

      final stray = result.pairings.firstWhere((p) => p.track.id == 'stray');
      expect(stray.match, isNull);
      expect(stray.evidence, contains('Nothing on this release'));
      expect(result.confidence, AlignmentConfidence.unsure);
    });

    test('a release that is not this record at all matches nothing', () {
      final ours = [
        file('a', title: 'x', duration: const Duration(seconds: 100)),
        file('b', title: 'x', duration: const Duration(seconds: 200)),
      ];
      final theirs = [
        song(1, 'Wrong', length: const Duration(minutes: 14)),
        song(2, 'Also Wrong', length: const Duration(minutes: 21)),
      ];

      final result = alignTracks(ours, theirs);
      expect(result.matchedCount, 0);
      expect(result.confidence, AlignmentConfidence.unsure);
      expect(result.isTrustworthy, isFalse);
    });
  });

  group('what counts as evidence', () {
    test('a lossy encoder a second or two out is still the same song', () {
      final ours = [
        file('a', title: 'x', duration: const Duration(milliseconds: 125400)),
      ];
      final theirs = [song(1, 'Opener', length: const Duration(seconds: 125))];

      final result = alignTracks(ours, theirs);
      expect(titleFor(result, 'a'), 'Opener');
      expect(result.confidence, AlignmentConfidence.certain);
    });

    test('titles carry it when the release has no lengths', () {
      // MusicBrainz does not always know how long a song is. When our own
      // titles are real, they are worth something.
      final ours = [
        file(
          'a',
          title: 'The Long One',
          duration: const Duration(seconds: 331),
        ),
        file('b', title: 'Opener', duration: const Duration(seconds: 125)),
      ];
      final theirs = [song(1, 'Opener'), song(2, 'The Long One')];

      final result = alignTracks(ours, theirs);
      expect(titleFor(result, 'a'), 'The Long One');
      expect(titleFor(result, 'b'), 'Opener');
      expect(
        result.confidence,
        AlignmentConfidence.likely,
        reason: 'matched, but on titles rather than on the audio',
      );
    });

    test('filenames are not titles and contribute nothing', () {
      // `01_track01` looks equally like every song on the record, so scoring it
      // would turn noise into a decision. With no lengths on the release either
      // there is genuinely nothing to check, and the answer is the running
      // order marked as the guess it is — never a confident rename.
      final ours = [
        file('a', title: '01_track01', duration: const Duration(seconds: 331)),
        file('b', title: '02_track02', duration: const Duration(seconds: 125)),
      ];
      final theirs = [song(1, 'Opener'), song(2, 'The Long One')];

      final result = alignTracks(ours, theirs);
      expect(result.usedFallbackOrder, isTrue);
      expect(result.isTrustworthy, isFalse);
      expect(result.confidence, AlignmentConfidence.unsure);
    });

    test('a complete numbering that matches is a check, not an assumption', () {
      // No lengths and no usable titles, but the numbering covers exactly the
      // positions the release lists, with no gaps and no repeats. That is a
      // claim about the record rather than a guess about a file.
      final ours = [
        file(
          'a',
          title: '01_track01',
          duration: const Duration(minutes: 4),
          trackNumber: 1,
        ),
        file(
          'b',
          title: '02_track02',
          duration: const Duration(minutes: 4),
          trackNumber: 2,
        ),
        file(
          'c',
          title: '03_track03',
          duration: const Duration(minutes: 4),
          trackNumber: 3,
        ),
      ];
      final theirs = [song(1, 'One'), song(2, 'Two'), song(3, 'Three')];

      final result = alignTracks(ours, theirs);
      expect(titleFor(result, 'a'), 'One');
      expect(titleFor(result, 'c'), 'Three');
      expect(result.confidence, AlignmentConfidence.likely);
    });

    test('a numbering with a hole in it is not', () {
      // 1, 2, 4 against a five-track release. The old code sorted these and
      // paired by index, which put song three's name on file four.
      final ours = [
        file(
          'a',
          title: 'x',
          duration: const Duration(minutes: 4),
          trackNumber: 1,
        ),
        file(
          'b',
          title: 'x',
          duration: const Duration(minutes: 4),
          trackNumber: 2,
        ),
        file(
          'c',
          title: 'x',
          duration: const Duration(minutes: 4),
          trackNumber: 4,
        ),
      ];
      final theirs = [
        song(1, 'One'),
        song(2, 'Two'),
        song(3, 'Three'),
        song(4, 'Four'),
        song(5, 'Five'),
      ];

      final result = alignTracks(ours, theirs);
      expect(
        result.matchedCount,
        0,
        reason: 'an incomplete numbering proves nothing about the record',
      );
      expect(result.confidence, AlignmentConfidence.unsure);
    });

    test('two songs of the same length are reported, not guessed at', () {
      // An album of three-minute pop songs has several of these. Picking the
      // higher score would be the old behaviour with a better argument.
      final ours = [
        file('a', title: 'x', duration: const Duration(seconds: 180)),
        file('b', title: 'x', duration: const Duration(seconds: 180)),
      ];
      final theirs = [
        song(1, 'One', length: const Duration(seconds: 180)),
        song(2, 'Two', length: const Duration(seconds: 180)),
      ];

      final result = alignTracks(ours, theirs);
      expect(result.confidence, AlignmentConfidence.unsure);
      expect(result.summary, contains('too close in length'));
    });
  });

  group('the last resort admits to itself', () {
    test('no evidence anywhere falls back to the order, and says so', () {
      final ours = [
        file('a', title: '01_track01', duration: Duration.zero),
        file('b', title: '02_track02', duration: Duration.zero),
      ];
      final theirs = [song(1, 'One'), song(2, 'Two')];

      final result = alignTracks(ours, theirs);

      expect(result.usedFallbackOrder, isTrue);
      expect(result.confidence, AlignmentConfidence.unsure);
      expect(
        result.isTrustworthy,
        isFalse,
        reason:
            'this is the old behaviour, and it is now the thing that '
            'has to be asked about rather than the default',
      );
      expect(result.summary, contains('guess'));
    });

    test('an empty album is answered rather than crashed on', () {
      final result = alignTracks(const [], [song(1, 'One')]);
      expect(result.pairings, isEmpty);
      expect(result.confidence, AlignmentConfidence.unsure);
    });
  });

  group('the evidence is stated in words', () {
    test('a length match says both lengths', () {
      final ours = [
        file('a', title: 'x', duration: const Duration(seconds: 222)),
      ];
      final theirs = [song(1, 'Opener', length: const Duration(seconds: 222))];

      final pairing = alignTracks(ours, theirs).pairings.single;
      expect(pairing.evidence, contains('3:42'));
    });
  });
}

/// The title the alignment decided belongs to a file.
String? titleFor(AlignmentResult result, String id) =>
    result.pairings.firstWhere((p) => p.track.id == id).match?.title;
