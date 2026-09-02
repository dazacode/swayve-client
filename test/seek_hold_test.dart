import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/features/player/seek_hold.dart';

/// The scrubber flicker, in the two pieces it was made of.
///
/// Dragging to the middle of a six-minute song and letting go made the bar snap
/// back to where the song used to be and then jump forward again. Two separate
/// lags produced it and each needed its own fix; this covers the one that lives
/// in the interface.
///
/// `seek` returns as soon as the request is made, so the position stream keeps
/// reporting the old position for a while afterwards. `PlayerController` holds
/// the destination for that. But a `StreamBuilder` rebuilt by `setState` does
/// not wait for a new event — it rebuilds immediately with the last value it
/// was handed, which during a drag is wherever the song genuinely was. So a
/// scrubber that dropped its drag value the moment the pointer lifted still
/// painted one frame at the old position, up to a stream tick wide.
void main() {
  group('a released drag stays where it was let go', () {
    test('until the stream reports somewhere near it', () {
      final hold = SeekHold()..hold(180000);

      // The engine has not moved yet: three ticks still reporting thirteen
      // seconds. Every one of them would have been a frame of flicker.
      expect(hold.resolve(13000), 180000);
      expect(hold.resolve(13200), 180000);
      expect(hold.resolve(13400), 180000);
      expect(hold.isHolding, isTrue);
    });

    test('and follows the song again the moment it arrives', () {
      final hold = SeekHold()..hold(180000);
      expect(hold.resolve(13000), 180000);

      expect(hold.resolve(180050), 180050);
      expect(hold.isHolding, isFalse);
    });

    test('close enough counts as arrived', () {
      // The engine lands on a frame boundary, not on the millisecond asked for.
      final hold = SeekHold()..hold(180000);
      expect(hold.resolve(179700), 179700);
      expect(hold.isHolding, isFalse);
    });

    test('and it does not take hold again as the song plays past it', () {
      // The failure a naive "is the position near the target" check would have:
      // once released, playback carries the position away from the target and
      // back past it on the next loop, and a hold that could re-arm itself
      // would freeze the bar at a point the song had already gone by.
      final hold = SeekHold()..hold(180000);
      hold.resolve(180000);

      expect(hold.resolve(181000), 181000);
      expect(hold.resolve(13000), 13000, reason: 'the song looped round');
      expect(hold.isHolding, isFalse);
    });

    test('nothing held is the stream, untouched', () {
      final hold = SeekHold();
      expect(hold.resolve(4200), 4200);
      expect(hold.isHolding, isFalse);
    });

    test('a hold can be abandoned outright', () {
      // A new song, or a stop. The old position stops meaning anything before
      // it was ever reached, and freezing the bar at it would be worse than the
      // flicker.
      final hold = SeekHold()..hold(180000);
      expect(hold.resolve(13000), 180000);

      hold.release();
      expect(hold.resolve(13000), 13000);
    });

    test('a second seek replaces the first', () {
      final hold = SeekHold()..hold(180000);
      expect(hold.resolve(13000), 180000);

      hold.hold(20000);
      expect(
        hold.resolve(13000),
        20000,
        reason: 'somebody dragged again before the first one landed',
      );
    });

    test('seeking backwards holds just the same', () {
      final hold = SeekHold()..hold(5000);
      expect(hold.resolve(200000), 5000);
      expect(hold.resolve(5100), 5100);
    });
  });
}
