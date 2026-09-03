import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../tokens/app_colors.dart';

/// Throws a short burst of confetti over whatever is already on screen.
///
/// Inserted into the *root* overlay rather than built into a screen, because
/// nothing that celebrates belongs inside the thing being celebrated: this
/// fires over the library, over Now Playing, over a sheet somebody happens to
/// have open, and it removes itself when it lands. Nothing below it moves, and
/// [IgnorePointer] means nothing below it stops working either — a burst that
/// swallowed a tap on the play button would be a bug wearing a party hat.
///
/// Returns without doing anything when the platform asks for reduced motion.
/// That is not a degraded path, it is the correct one: this is decoration
/// carrying no information the message beside it doesn't already state, which
/// makes it exactly the kind of animation the setting exists to remove.
void showConfettiBurst(BuildContext context) {
  if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return;

  // The root overlay, so a burst survives the route it was fired from being
  // popped, and so it draws above every navigator rather than inside one.
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => ConfettiBurst(
      onFinished: () {
        // Guarded: the overlay can be torn down under it — an app closing
        // mid-burst — and removing an entry twice throws.
        if (entry.mounted) entry.remove();
      },
    ),
  );
  overlay.insert(entry);
}

/// The burst itself: paper, gravity, and about two and a half seconds.
///
/// Public so it can be pumped in a test without an overlay, a route or a
/// reason to celebrate. Prefer [showConfettiBurst] everywhere else — it is the
/// one that knows about reduced motion.
class ConfettiBurst extends StatefulWidget {
  const ConfettiBurst({
    this.onFinished,
    this.pieces = 46,
    this.seed = 7,
    super.key,
  });

  /// Called once the last piece is off the bottom of the screen.
  final VoidCallback? onFinished;

  /// How much paper. Enough to read as a burst, few enough that a phone that
  /// is also decoding audio doesn't notice it.
  final int pieces;

  /// Fixed rather than drawn from the clock, so the same burst is the same
  /// burst every time — which is what makes a test of it possible at all.
  /// Randomness here is for *variety within one burst*, not between runs.
  final int seed;

  @override
  State<ConfettiBurst> createState() => _ConfettiBurstState();
}

class _ConfettiBurstState extends State<ConfettiBurst>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 2600);

  late final AnimationController _fall = AnimationController(
    vsync: this,
    duration: _duration,
  );

  late final List<_Piece> _paper = _deal(widget.pieces, widget.seed);

  @override
  void initState() {
    super.initState();
    _fall.forward().whenComplete(() {
      if (mounted) widget.onFinished?.call();
    });
  }

  @override
  void dispose() {
    _fall.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _fall,
          builder: (context, _) => CustomPaint(
            painter: _ConfettiPainter(paper: _paper, t: _fall.value),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

/// One piece of paper, and everything about how it falls.
class _Piece {
  const _Piece({
    required this.start,
    required this.drift,
    required this.wobble,
    required this.delay,
    required this.fall,
    required this.spin,
    required this.tilt,
    required this.length,
    required this.width,
    required this.color,
  });

  /// Where it enters, across the width, 0 to 1.
  final double start;

  /// How far sideways it travels on the way down, in screen widths.
  final double drift;

  /// How many times it swings across that drift. A piece of paper does not
  /// fall in a straight line, and one that does reads as a pixel, not paper.
  final double wobble;

  /// A fraction of the burst spent above the top edge, so the paper arrives as
  /// a scatter rather than as a rank.
  final double delay;

  /// How far down it gets by the end, in screen heights. Over one, always:
  /// every piece has to leave, or the burst ends with litter on the screen.
  final double fall;

  /// Turns, over the whole fall.
  final double spin;

  /// Where in its rotation it starts.
  final double tilt;

  final double length;
  final double width;
  final Color color;
}

/// Deals a burst.
///
/// The ranges are the whole design of the thing, so they are written as one
/// block rather than spread through the painter: paper is small, falls a
/// little faster than it drifts, and spins about a turn a second. The palette
/// is the launch sweep — see [AppColors.skyStart] for why it is those three
/// and not a rainbow.
List<_Piece> _deal(int count, int seed) {
  final random = math.Random(seed);
  const palette = [
    AppColors.skyStart,
    AppColors.skyMid,
    AppColors.skyEnd,
    AppColors.positive,
    AppColors.caution,
  ];

  return [
    for (var i = 0; i < count; i++)
      _Piece(
        start: random.nextDouble(),
        // Signed, so half the burst crosses left and half right.
        drift: (random.nextDouble() - 0.5) * 0.36,
        wobble: 1 + random.nextDouble() * 2,
        delay: random.nextDouble() * 0.34,
        fall: 1.25 + random.nextDouble() * 0.5,
        spin: 1.5 + random.nextDouble() * 3.5,
        tilt: random.nextDouble() * math.pi,
        length: 8 + random.nextDouble() * 8,
        width: 3 + random.nextDouble() * 4,
        color: palette[random.nextInt(palette.length)],
      ),
  ];
}

class _ConfettiPainter extends CustomPainter {
  const _ConfettiPainter({required this.paper, required this.t});

  final List<_Piece> paper;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..style = PaintingStyle.fill;

    for (final piece in paper) {
      // Its own clock: nothing happens to a piece before its delay, and what
      // is left of the burst afterwards is the whole of its fall.
      final local = ((t - piece.delay) / (1 - piece.delay)).clamp(0.0, 1.0);
      if (local <= 0) continue;

      // Accelerating, but not by much. True gravity over two and a half
      // seconds throws the paper off the bottom in the first half-second and
      // leaves the rest of the burst empty; this keeps it in the air.
      final travelled = local * (0.45 + 0.55 * local);

      final y = (-0.08 + piece.fall * travelled) * size.height;
      if (y > size.height + piece.length) continue;

      final x =
          (piece.start +
              piece.drift * travelled +
              0.03 * math.sin(local * piece.wobble * math.pi * 2)) *
          size.width;

      // Gone before it lands, so nothing ever appears to pile up at the edge.
      final fade = local < 0.75 ? 1.0 : (1 - local) / 0.25;

      // The flutter: a rectangle seen edge-on is a line, and scaling one axis
      // by the cosine of its own spin is what turns a spinning rectangle into
      // a piece of paper turning over. Floored, so it never fully vanishes.
      final turn = piece.tilt + piece.spin * local * math.pi * 2;
      final face = math.max(0.2, math.cos(turn * 1.7).abs());

      paint.color = piece.color.withValues(alpha: fade);

      canvas
        ..save()
        ..translate(x, y)
        ..rotate(turn)
        ..scale(1, face)
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: piece.width,
              height: piece.length,
            ),
            const Radius.circular(1),
          ),
          paint,
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) =>
      old.t != t || !identical(old.paper, paper);
}
