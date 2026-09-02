import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/audio/equalizer.dart';
import '../../core/utils/haptics.dart';
import '../../design/design.dart';

/// The equaliser: the response curve on top, the bands that make it below.
///
/// The curve is not decoration. It is drawn by evaluating the same filters that
/// are running in the native effect, at the same sample rate, so what's on
/// screen is a measurement rather than an impression.
class EqualizerPanel extends StatefulWidget {
  const EqualizerPanel({
    required this.curve,
    required this.onChanged,
    required this.sampleRate,
    this.enabled = true,
    super.key,
  });

  final EqCurve curve;

  /// Fired continuously while dragging, so the sound follows the finger.
  final void Function(int band, double gainDb) onChanged;

  /// The rate the filters are designed for — the curve shifts with it.
  final double sampleRate;

  /// False when there is no native effect to drive, which greys the whole
  /// panel rather than letting someone adjust something inaudible.
  final bool enabled;

  @override
  State<EqualizerPanel> createState() => _EqualizerPanelState();
}

class _EqualizerPanelState extends State<EqualizerPanel> {
  /// The band being dragged, so its value can be called out.
  int? _active;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: widget.enabled ? 1 : 0.4,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ResponseCurve(
            curve: widget.curve,
            sampleRate: widget.sampleRate,
            highlighted: _active,
          ),
          const SizedBox(height: AppSpace.lg),
          SizedBox(
            // Every piece of a band column is a fixed height, so this total is
            // arithmetic rather than a guess: readout + track + gap + label.
            height: _Band.columnHeight,
            child: Row(
              children: [
                for (var i = 0; i < kEqBandCount; i++)
                  Expanded(
                    child: _Band(
                      index: i,
                      gainDb: widget.curve.gainAt(i),
                      isActive: _active == i,
                      enabled: widget.enabled,
                      onStart: () => setState(() => _active = i),
                      onEnd: () => setState(() => _active = null),
                      onChanged: (gain) => widget.onChanged(i, gain),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One vertical band control.
///
/// The whole column is the target, not just the thumb: on a phone ten bands
/// across a screen leaves each one narrow, and a drag that has to start on a
/// small circle is a drag that misses.
class _Band extends StatelessWidget {
  const _Band({
    required this.index,
    required this.gainDb,
    required this.isActive,
    required this.enabled,
    required this.onStart,
    required this.onEnd,
    required this.onChanged,
  });

  final int index;
  final double gainDb;
  final bool isActive;
  final bool enabled;
  final VoidCallback onStart;
  final VoidCallback onEnd;
  final ValueChanged<double> onChanged;

  static const double _trackHeight = 132;

  /// Height of the gain readout above the track, and of the frequency label
  /// below it. Both are fixed so that Dynamic Type — which this app allows up
  /// to 1.3× — can't push the column past the height its parent reserved.
  static const double _labelHeight = 22;

  /// What the row must reserve for one column.
  static const double columnHeight =
      _labelHeight + _trackHeight + AppSpace.xs + _labelHeight;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: enabled
          ? (details) {
              onStart();
              Haptics.toggle();
              _update(context, details.localPosition.dy);
            }
          : null,
      onVerticalDragUpdate: enabled
          ? (details) => _update(context, details.localPosition.dy)
          : null,
      onVerticalDragEnd: enabled ? (_) => onEnd() : null,
      onVerticalDragCancel: enabled ? onEnd : null,
      // A tap on the label area resets just that band, which is quicker than
      // dragging back to a centre you can't feel.
      onDoubleTap: enabled
          ? () {
              Haptics.toggle();
              onChanged(0);
            }
          : null,
      child: Column(
        children: [
          SizedBox(
            height: _labelHeight,
            child: Center(
              // A gain is a measurement, so it is set in the technical voice
              // rather than in the interface's own.
              child: Text(
                gainDb == 0 ? '' : _formatGain(gainDb),
                style: AppType.monoSmall.copyWith(
                  color: isActive ? music.accent : music.textDisabled,
                  fontWeight: isActive ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ),
          ),
          SizedBox(
            height: _trackHeight,
            child: CustomPaint(
              painter: _BandPainter(
                gainDb: gainDb,
                isActive: isActive,
                // A painter cannot read a theme, so every colour it needs is
                // handed to it, and every one of them is part of
                // `shouldRepaint` for the same reason: the accent changes when
                // the record does and the ground changes when the lights come
                // on, and neither would otherwise redraw the track.
                accent: music.accent,
                wash: music.accentWash,
                track: music.surfaceRaised,
                zeroLine: music.dividerStrong,
              ),
              size: const Size.fromHeight(_trackHeight),
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          SizedBox(
            height: _labelHeight,
            child: Center(
              child: Text(
                _frequencyLabel(index),
                style: AppType.monoSmall.copyWith(color: music.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Turns a position in the column into a gain, with the top of the track
  /// meaning maximum boost.
  void _update(BuildContext context, double localY) {
    // The readout above the track offsets the drag, so the height it occupies
    // is removed here rather than being felt as a constant offset in the gain.
    final y = (localY - _labelHeight).clamp(0.0, _trackHeight);
    final fraction = 1 - (y / _trackHeight);
    final gain = (fraction * 2 - 1) * kEqMaxGainDb;
    // Half-decibel steps: fine enough to be useful, coarse enough that the
    // same setting can be found again.
    onChanged((gain * 2).roundToDouble() / 2);
  }
}

String _formatGain(double db) {
  final rounded = (db * 2).roundToDouble() / 2;
  final text = rounded == rounded.roundToDouble()
      ? rounded.round().toString()
      : rounded.toStringAsFixed(1);
  return rounded > 0 ? '+$text' : text;
}

String _frequencyLabel(int index) {
  final hz = kEqFrequencies[index];
  if (hz >= 1000) {
    final k = hz / 1000;
    return k == k.roundToDouble()
        ? '${k.round()}k'
        : '${k.toStringAsFixed(1)}k';
  }
  return hz.round().toString();
}

class _BandPainter extends CustomPainter {
  const _BandPainter({
    required this.gainDb,
    required this.isActive,
    required this.accent,
    required this.wash,
    required this.track,
    required this.zeroLine,
  });

  final double gainDb;
  final bool isActive;
  final Color accent;
  final Color wash;

  /// The empty part of the slider, and the thumb of a band sitting at unity.
  /// [MusicTheme.surfaceRaised], handed in because a painter has no context.
  final Color track;

  /// The unity mark across the middle, and the ring round a thumb at zero.
  final Color zeroLine;

  @override
  void paint(Canvas canvas, Size size) {
    final centreX = size.width / 2;
    final middleY = size.height / 2;
    const trackWidth = 3.0;

    final trackPaint = Paint()
      ..color = track
      ..strokeWidth = trackWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(
      Offset(centreX, 0),
      Offset(centreX, size.height),
      trackPaint,
    );

    // The zero line, so unity is visible without reading the numbers.
    canvas.drawLine(
      Offset(centreX - 5, middleY),
      Offset(centreX + 5, middleY),
      Paint()
        ..color = zeroLine
        ..strokeWidth = 1,
    );

    final fraction = (gainDb / kEqMaxGainDb).clamp(-1.0, 1.0);
    final thumbY = middleY - fraction * middleY;

    if (gainDb != 0) {
      canvas.drawLine(
        Offset(centreX, middleY),
        Offset(centreX, thumbY),
        Paint()
          ..color = accent
          ..strokeWidth = trackWidth
          ..strokeCap = StrokeCap.round,
      );
    }

    final thumbRadius = isActive ? 8.0 : 6.0;
    if (isActive) {
      canvas.drawCircle(
        Offset(centreX, thumbY),
        thumbRadius + 5,
        Paint()..color = wash,
      );
    }
    canvas
      ..drawCircle(
        Offset(centreX, thumbY),
        thumbRadius,
        Paint()..color = gainDb == 0 ? track : accent,
      )
      ..drawCircle(
        Offset(centreX, thumbY),
        thumbRadius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = gainDb == 0 ? zeroLine : accent,
      );
  }

  @override
  bool shouldRepaint(_BandPainter old) =>
      old.gainDb != gainDb ||
      old.isActive != isActive ||
      old.accent != accent ||
      old.wash != wash ||
      old.track != track ||
      old.zeroLine != zeroLine;
}

/// The frequency response of the whole curve, drawn from the filters.
class _ResponseCurve extends StatelessWidget {
  const _ResponseCurve({
    required this.curve,
    required this.sampleRate,
    this.highlighted,
  });

  final EqCurve curve;
  final double sampleRate;
  final int? highlighted;

  /// How tall the response plot is drawn.
  ///
  /// Off the spacing scale rather than the 116 that was written here: tall
  /// enough that a shelf at ±12 dB is a visible slope and not a twitch, short
  /// enough that the ten sliders under it are still on screen with it.
  static const double _plotHeight = AppSpace.xxxl + AppSpace.xxl;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Container(
      height: _plotHeight,
      width: double.infinity,
      // A plot well rather than a card: one surface value away from the canvas,
      // a hairline, and nothing else. It is holding a measurement, not
      // grouping a section.
      decoration: BoxDecoration(
        color: music.surface,
        borderRadius: AppRadii.allSmall,
        border: Border.all(color: music.divider),
      ),
      child: ClipRRect(
        borderRadius: AppRadii.allSmall,
        child: CustomPaint(
          painter: _ResponsePainter(
            curve: curve,
            sampleRate: sampleRate,
            highlighted: highlighted,
            accent: music.accent,
            guide: music.divider,
            zeroLine: music.dividerStrong,
          ),
        ),
      ),
    );
  }
}

class _ResponsePainter extends CustomPainter {
  const _ResponsePainter({
    required this.accent,
    required this.guide,
    required this.zeroLine,
    required this.curve,
    required this.sampleRate,
    this.highlighted,
  });

  final EqCurve curve;
  final double sampleRate;
  final int? highlighted;

  /// The live accent. A painter has no `BuildContext` to read a theme from, so
  /// the colour is handed in and compared in [shouldRepaint].
  final Color accent;

  /// The ±6 dB guides, and the 0 dB line, on the same terms as [accent]: they
  /// are ground colours now rather than constants, so they arrive the same way
  /// and are compared the same way.
  final Color guide;
  final Color zeroLine;

  /// Vertical range of the plot. Wider than the ±12 dB the bands allow, so a
  /// maxed-out band doesn't touch the edge of its own graph.
  static const double _range = 15;

  static const double _minHz = 20;
  static const double _maxHz = 20000;

  @override
  void paint(Canvas canvas, Size size) {
    final middleY = size.height / 2;

    // Horizontal guides at 0 and ±6 dB.
    final guidePaint = Paint()
      ..color = guide
      ..strokeWidth = 1;
    for (final db in const [-6.0, 6.0]) {
      final y = middleY - (db / _range) * middleY;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), guidePaint);
    }
    canvas.drawLine(
      Offset(0, middleY),
      Offset(size.width, middleY),
      Paint()
        ..color = zeroLine
        ..strokeWidth = 1,
    );

    // The response itself, sampled across the audible range on a log scale —
    // the scale hearing actually works on.
    final path = Path();
    final points = <Offset>[];
    const steps = 140;
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final hz = _minHz * math.pow(_maxHz / _minHz, t);
      final db = curve.responseDbAt(hz.toDouble(), sampleRate: sampleRate);
      final x = t * size.width;
      final y = (middleY - (db / _range) * middleY)
          .clamp(0.0, size.height)
          .toDouble();
      points.add(Offset(x, y));
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    // A wash under the line, which reads as "this much is being added or taken
    // away" far faster than the line alone.
    final fill = Path.from(path)
      ..lineTo(size.width, middleY)
      ..lineTo(0, middleY)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          // The accent, fading out downward, and kept faint: the line is the
          // measurement and the wash is only there to say which side of zero
          // the curve is on.
          colors: [
            accent.withValues(alpha: 0.20),
            accent.withValues(alpha: 0.03),
          ],
        ).createShader(Offset.zero & size),
    );

    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..color = accent,
    );

    // A marker on the band currently under the finger.
    final band = highlighted;
    if (band != null && band < kEqFrequencies.length) {
      final hz = kEqFrequencies[band];
      final t = math.log(hz / _minHz) / math.log(_maxHz / _minHz);
      final x = (t * size.width).clamp(0.0, size.width);
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = accent.withValues(alpha: 0.35)
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(_ResponsePainter old) =>
      old.curve != curve ||
      old.sampleRate != sampleRate ||
      old.highlighted != highlighted ||
      old.accent != accent ||
      old.guide != guide ||
      old.zeroLine != zeroLine;
}
