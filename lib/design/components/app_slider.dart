import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../theme/music_theme.dart';

/// A horizontal drag slider — the seek bar and the volume control.
///
/// Material's `Slider` always mounts an `OverlayPortal` for its value
/// indicator, even with `showValueIndicator: ShowValueIndicator.never` —
/// confirmed from source by the Flutter team in
/// https://github.com/flutter/flutter/issues/190357, still open. That portal
/// serializes an orphan semantics node the Windows accessibility bridge
/// rejects, corrupting the AXTree until the process crashes — the same
/// failure family [HoverTip] routes `Tooltip` around, just from a different
/// widget, and with no theme flag able to skip it.
///
/// So on real Windows this never mounts `Slider` at all: it draws its own
/// track and thumb and drives them from a plain `Semantics(slider: true)`
/// node, which carries no portal to corrupt. Everywhere else it is Material's
/// ordinary slider, themed to match.
class AppSlider extends StatefulWidget {
  const AppSlider({
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    this.min = 0,
    this.max = 1,
    this.trackHeight = 3,
    this.thumbRadius = 5,
    this.activeColor,
    this.inactiveColor,
    this.thumbColor,
    this.semanticLabel,
    super.key,
  });

  final double value;
  final double min;
  final double max;

  /// Null disables the slider, exactly as it does on [Slider].
  final ValueChanged<double>? onChanged;

  final ValueChanged<double>? onChangeEnd;

  final double trackHeight;
  final double thumbRadius;

  /// The filled part of the track. Null takes the live accent, which is what
  /// a seek bar wants — it is playback, and playback is what the accent means.
  /// A volume slider passes a grey explicitly, because how loud this machine
  /// is playing is a setting rather than the music.
  final Color? activeColor;

  /// The empty part of the track, and the thumb.
  ///
  /// Both are nullable and resolved against the theme in `build` rather than
  /// defaulted to a constant in the constructor, which is what they used to be.
  /// A default argument has to be a compile-time constant, and the ground is no
  /// longer one — a slider whose empty track was frozen at `#1B1B1B` would draw
  /// a near-black bar across a white page. Null now means "whatever this ground
  /// says", which is what every caller in the product actually wanted; not one
  /// of them ever passed either of these.
  final Color? inactiveColor;
  final Color? thumbColor;

  /// Read before the value, e.g. "Volume". Matches `Slider.semanticFormatterCallback`'s
  /// absence: without one, only the percentage is announced.
  final String? semanticLabel;

  @override
  State<AppSlider> createState() => _AppSliderState();
}

class _AppSliderState extends State<AppSlider> {
  bool _hovered = false;
  bool _dragging = false;

  bool get _enabled => widget.onChanged != null;

  double get _range => widget.max - widget.min;

  double _clamped(double value) => value.clamp(widget.min, widget.max);

  /// Material's own default step when a `Slider` has no `divisions`: 5% of
  /// the range, per keyboard press or accessibility increase/decrease.
  double get _step => _range == 0 ? 0 : _range * 0.05;

  /// Where [_moveTo] last placed the thumb, so a plain tap — which never
  /// fires the drag callbacks below — still has a value to hand
  /// [onChangeEnd] once the finger lifts. Without this a tap moved the thumb
  /// on screen and nothing else: [onChangeEnd] is the only callback that
  /// ever reaches the player, so the seek this thumb is showing never
  /// actually happened, and the display stays pinned to that spot forever —
  /// every caller only clears its own drag value from inside
  /// [onChangeEnd].
  double? _lastMoved;

  void _moveTo(double dx, double width) {
    if (!_enabled || width <= 0) return;
    final fraction = (dx / width).clamp(0.0, 1.0);
    final value = _clamped(widget.min + fraction * _range);
    _lastMoved = value;
    widget.onChanged!(value);
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final active = widget.activeColor ?? music.accent;
    final inactive = widget.inactiveColor ?? music.surfaceRaised;
    final thumb = widget.thumbColor ?? music.textPrimary;

    if (!AppPlatform.isWindowsDevice) {
      return SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: widget.trackHeight,
          activeTrackColor: active,
          inactiveTrackColor: inactive,
          thumbColor: thumb,
          overlayColor: active.withValues(alpha: 0.12),
          thumbShape: RoundSliderThumbShape(
            enabledThumbRadius: widget.thumbRadius,
            elevation: 0,
            pressedElevation: 0,
          ),
          overlayShape: RoundSliderOverlayShape(
            overlayRadius: widget.thumbRadius * 2.8,
          ),
          trackShape: const RoundedRectSliderTrackShape(),
          showValueIndicator: ShowValueIndicator.never,
        ),
        child: Slider(
          min: widget.min,
          max: widget.max,
          value: _clamped(widget.value),
          onChanged: widget.onChanged,
          onChangeEnd: widget.onChangeEnd,
          label: widget.semanticLabel,
        ),
      );
    }

    final fraction = _range == 0
        ? 0.0
        : (_clamped(widget.value) - widget.min) / _range;
    final percent = (fraction * 100).round();
    final thumbDiameter = widget.thumbRadius * 2;
    final overlayDiameter = _hovered || _dragging
        ? widget.thumbRadius * 5.6
        : 0.0;

    return Semantics(
      slider: true,
      enabled: _enabled,
      label: widget.semanticLabel,
      value: '$percent%',
      increasedValue: '${(percent + 5).clamp(0, 100)}%',
      decreasedValue: '${(percent - 5).clamp(0, 100)}%',
      onIncrease: _enabled
          ? () => widget.onChanged!(_clamped(widget.value + _step))
          : null,
      onDecrease: _enabled
          ? () => widget.onChanged!(_clamped(widget.value - _step))
          : null,
      child: MouseRegion(
        cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: SizedBox(
          height: widget.thumbRadius * 5.6,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (details) =>
                    _moveTo(details.localPosition.dx, width),
                // Wins the gesture arena over the drag callbacks below when
                // the pointer never moves past the touch slop — a click that
                // lands and lifts in place, which is most seek-bar taps.
                onTapUp: _enabled
                    ? (_) => widget.onChangeEnd?.call(
                        _lastMoved ?? _clamped(widget.value),
                      )
                    : null,
                onHorizontalDragStart: _enabled
                    ? (details) {
                        setState(() => _dragging = true);
                        _moveTo(details.localPosition.dx, width);
                      }
                    : null,
                onHorizontalDragUpdate: _enabled
                    ? (details) => _moveTo(details.localPosition.dx, width)
                    : null,
                onHorizontalDragEnd: _enabled
                    ? (_) {
                        setState(() => _dragging = false);
                        widget.onChangeEnd?.call(_clamped(widget.value));
                      }
                    : null,
                child: Stack(
                  alignment: Alignment.centerLeft,
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      height: widget.trackHeight,
                      decoration: BoxDecoration(
                        color: inactive,
                        borderRadius: BorderRadius.circular(
                          widget.trackHeight / 2,
                        ),
                      ),
                    ),
                    Container(
                      width: (width * fraction).clamp(0, width),
                      height: widget.trackHeight,
                      decoration: BoxDecoration(
                        color: _enabled ? active : music.textDisabled,
                        borderRadius: BorderRadius.circular(
                          widget.trackHeight / 2,
                        ),
                      ),
                    ),
                    Positioned(
                      left:
                          (width * fraction).clamp(0, width) -
                          thumbDiameter / 2,
                      child: Container(
                        width: overlayDiameter,
                        height: overlayDiameter,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: active.withValues(alpha: 0.16),
                        ),
                        child: Container(
                          width: thumbDiameter,
                          height: thumbDiameter,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _enabled ? thumb : music.textDisabled,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
