import 'package:material_ui/material_ui.dart';

import '../../design/design.dart';

/// Two concept diagrams for the listening test's narrative side.
///
/// Both explain the *general* idea being tested — what "tone" and "space" mean
/// as questions — never how any lettered candidate answers them. The test is
/// blind on purpose (see the class doc on `SoundTunerScreen`), so nothing here
/// may hint at which option is which: no accent colour, no labels naming a
/// candidate, no arrows pointing at one side as though it were the answer.
///
/// Static on purpose too. The concept a diagram illustrates doesn't change
/// while the listener is comparing candidates, so there is no controller, no
/// live data and nothing to keep in sync — only the reading of it changes, as
/// the prose above it changes.

/// Suggests two overlapping frequency-response shapes: weight held low, and
/// weight held high. This is the shape of the *question* the tone step asks —
/// not a rendering of any preset's actual curve.
///
/// Public rather than private, unlike most widgets this small in this
/// product: it is used from `sound_tuner_screen.dart`, a different library,
/// and Dart's privacy is per-file.
class ToneDiagram extends StatelessWidget {
  const ToneDiagram({super.key});

  static const double _plotHeight = 52;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: _plotHeight,
          width: double.infinity,
          child: CustomPaint(
            painter: _ToneDiagramPainter(
              axis: music.divider,
              ink: music.textPrimary,
            ),
          ),
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'low ↔ high',
          style: AppType.caption.copyWith(color: music.textSecondary),
        ),
      ],
    );
  }
}

class _ToneDiagramPainter extends CustomPainter {
  const _ToneDiagramPainter({required this.axis, required this.ink});

  /// The frequency axis. [MusicTheme.divider], handed in because a painter has
  /// no [BuildContext] to read a theme from.
  final Color axis;

  /// The one hue both response shapes are filled in, held back at two
  /// different alphas rather than reached for as two different colours.
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final baseline = size.height * 0.86;

    canvas.drawLine(
      Offset(0, baseline),
      Offset(size.width, baseline),
      Paint()
        ..color = axis
        ..strokeWidth = 1,
    );

    // Weighted low: tall at the left, settling toward the axis on the right.
    final low = Path()
      ..moveTo(0, baseline)
      ..lineTo(0, baseline - size.height * 0.62)
      ..quadraticBezierTo(
        size.width * 0.32,
        baseline - size.height * 0.78,
        size.width * 0.58,
        baseline - size.height * 0.22,
      )
      ..quadraticBezierTo(
        size.width * 0.8,
        baseline - size.height * 0.06,
        size.width,
        baseline,
      )
      ..close();
    canvas.drawPath(low, Paint()..color = ink.withValues(alpha: 0.12));

    // Weighted high: the same shape, mirrored — tall at the right.
    final high = Path()
      ..moveTo(0, baseline)
      ..quadraticBezierTo(
        size.width * 0.2,
        baseline - size.height * 0.06,
        size.width * 0.42,
        baseline - size.height * 0.22,
      )
      ..quadraticBezierTo(
        size.width * 0.68,
        baseline - size.height * 0.78,
        size.width,
        baseline - size.height * 0.62,
      )
      ..lineTo(size.width, baseline)
      ..close();
    canvas.drawPath(high, Paint()..color = ink.withValues(alpha: 0.20));
  }

  @override
  bool shouldRepaint(_ToneDiagramPainter old) =>
      old.axis != axis || old.ink != ink;
}

/// Suggests two channels held apart, and the same two channels let to blend
/// toward the far side. This is the shape of the *question* the space step
/// asks — a pair of ears, a pair of paths, drawn twice.
///
/// Public for the same reason as [ToneDiagram]: it is reached from a
/// different file.
class SpaceDiagram extends StatelessWidget {
  const SpaceDiagram({super.key});

  static const double _rowHeight = 24;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: _rowHeight,
          width: double.infinity,
          child: CustomPaint(
            painter: _SpaceDiagramPainter(ink: music.textPrimary, blend: false),
          ),
        ),
        const SizedBox(height: AppSpace.xxs),
        SizedBox(
          height: _rowHeight,
          width: double.infinity,
          child: CustomPaint(
            painter: _SpaceDiagramPainter(ink: music.textPrimary, blend: true),
          ),
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          'separate ↔ blended',
          style: AppType.caption.copyWith(color: music.textSecondary),
        ),
      ],
    );
  }
}

class _SpaceDiagramPainter extends CustomPainter {
  const _SpaceDiagramPainter({required this.ink, required this.blend});

  /// The one hue both the circles and the paths between them are drawn in.
  final Color ink;

  /// False draws the paths parallel — the channels kept apart. True curves
  /// them toward each other partway across — the channels blending toward the
  /// far side.
  final bool blend;

  static const double _radius = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final left = Offset(_radius + 1, cy);
    final right = Offset(size.width - _radius - 1, cy);

    final linePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = ink.withValues(alpha: 0.14);

    if (blend) {
      final toFar = Path()
        ..moveTo(left.dx, cy - 5)
        ..quadraticBezierTo(size.width * 0.5, cy - 5, right.dx, cy + 2);
      final fromFar = Path()
        ..moveTo(right.dx, cy + 5)
        ..quadraticBezierTo(size.width * 0.5, cy + 5, left.dx, cy - 2);
      canvas
        ..drawPath(toFar, linePaint)
        ..drawPath(fromFar, linePaint);
    } else {
      canvas
        ..drawLine(Offset(left.dx, cy - 5), Offset(right.dx, cy - 5), linePaint)
        ..drawLine(
          Offset(left.dx, cy + 5),
          Offset(right.dx, cy + 5),
          linePaint,
        );
    }

    final dotPaint = Paint()..color = ink.withValues(alpha: 0.22);
    canvas
      ..drawCircle(left, _radius, dotPaint)
      ..drawCircle(right, _radius, dotPaint);
  }

  @override
  bool shouldRepaint(_SpaceDiagramPainter old) =>
      old.ink != ink || old.blend != blend;
}
