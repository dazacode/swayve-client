import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/core/services/queue_order.dart';
import 'package:music_sync/core/models/track.dart';

Track _track(String id) => Track(
  id: id,
  hash: 'hash-$id',
  title: id,
  artist: 'Artist',
  albumArtist: 'Artist',
  album: 'Album',
  duration: const Duration(minutes: 3),
  format: 'mp3',
  fileSize: 1000,
  dateAdded: DateTime(2026),
  lastModified: DateTime(2026),
);

List<String> _ids(List<Track> tracks) => [for (final t in tracks) t.id];

void main() {
  final album = [
    for (final id in ['a', 'b', 'c', 'd', 'e']) _track(id),
  ];

  group('rollShuffled', () {
    test('keeps the anchored song playing by putting it first', () {
      for (var seed = 0; seed < 25; seed++) {
        final rolled = rollShuffled(
          album,
          anchor: album[3],
          random: Random(seed),
        );
        expect(rolled.first.id, 'd');
      }
    });

    test('never loses or duplicates a song', () {
      final rolled = rollShuffled(album, anchor: album[2], random: Random(7));
      expect(rolled, hasLength(album.length));
      expect(_ids(rolled).toSet(), _ids(album).toSet());
    });

    test('without an anchor it can start anywhere', () {
      // An album's Shuffle button must not always open on track one.
      final firsts = {
        for (var seed = 0; seed < 40; seed++)
          rollShuffled(album, random: Random(seed)).first.id,
      };
      expect(firsts.length, greaterThan(1));
    });

    test('leaves the source list untouched', () {
      rollShuffled(album, anchor: album[1], random: Random(1));
      expect(_ids(album), ['a', 'b', 'c', 'd', 'e']);
    });

    test('an anchor that is not in the list is ignored, not inserted', () {
      final rolled = rollShuffled(
        album,
        anchor: _track('zzz'),
        random: Random(3),
      );
      expect(_ids(rolled).toSet(), _ids(album).toSet());
    });
  });

  group('moveItem', () {
    test('moves forward using the post-removal destination index', () {
      // Dragging 'a' to sit between 'b' and 'c' reports to == 1.
      expect(_ids(moveItem(album, 0, 1)), ['b', 'a', 'c', 'd', 'e']);
    });

    test('moves backward', () {
      expect(_ids(moveItem(album, 4, 0)), ['e', 'a', 'b', 'c', 'd']);
    });

    test('moving to the end keeps every song', () {
      final moved = moveItem(album, 1, 4);
      expect(_ids(moved), ['a', 'c', 'd', 'e', 'b']);
    });

    test('a no-op drag changes nothing', () {
      expect(_ids(moveItem(album, 2, 2)), _ids(album));
    });

    test('out-of-range indices are survived rather than thrown', () {
      expect(_ids(moveItem(album, 9, 0)), _ids(album));
      expect(moveItem(album, 0, 99), hasLength(album.length));
    });

    test('leaves the source list untouched', () {
      moveItem(album, 0, 3);
      expect(_ids(album), ['a', 'b', 'c', 'd', 'e']);
    });
  });

  group('reordering a shuffled queue', () {
    test('rearranges the roll without disturbing the original sequence', () {
      // This is the case that used to be refused: with shuffle on, a drag
      // still has to mean something, and turning shuffle back off has to
      // bring the album's real order back.
      final natural = album;
      final rolled = rollShuffled(
        natural,
        anchor: natural[0],
        random: Random(4),
      );

      final dragged = moveItem(rolled, 3, 1);

      expect(_ids(dragged).toSet(), _ids(natural).toSet());
      expect(_ids(dragged), isNot(_ids(rolled)));
      expect(_ids(natural), ['a', 'b', 'c', 'd', 'e']);
    });
  });
}
