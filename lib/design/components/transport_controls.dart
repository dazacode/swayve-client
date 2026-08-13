import 'package:flutter/material.dart';

import '../tokens/app_colors.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';
import 'hover_tip.dart';

/// The play button.
///
/// One shape, three sizes, and nothing else in the product is a filled circle.
/// That exclusivity is the point: at 64pt on Now Playing, 48pt on an album
/// header and 32pt in the desktop strip it is recognisably the same object, and
/// the eye finds it before it reads anything.
///
/// Signal Blue, not white. This is the one control the accent exists for.
class PlayButton extends StatefulWidget {
  const PlayButton({
    required this.isPlaying,
    required this.onPressed,
    this.size = 64,
    this.loading = false,
    this.tooltip,
    super.key,
  });

  /// Sized for a full-screen player.
  static const double large = 64;

  /// Sized for an album or artist header.
  static const double medium = 48;

  /// Sized for the desktop transport strip.
  static const double small = 32;

  final bool isPlaying;
  final VoidCallback? onPressed;
  final double size;

  /// Shows a spinner in place of the glyph while the engine buffers, so the
  /// button doesn't claim to be playing before any sound arrives.
  final bool loading;

  /// Desktop hover text. Routed through [HoverTip], never a bare `Tooltip`.
  final String? tooltip;

  @override
  State<PlayButton> createState() => _PlayButtonState();
}

class _PlayButtonState extends State<PlayButton> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final glyphSize = widget.size * 0.5;

    final fill = !enabled
        ? AppColors.surfaceRaised
        : _pressed
            ? AppColors.accentPressed
            : _hovered
                ? AppColors.accentHover
                : AppColors.accent;

    Widget button = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        // Without this, the gap between the circle and the edge of the hit
        // target is dead: at [small] the circle is 32pt inside a 44pt target,
        // and a thumb landing in that 6pt ring would hit whatever is behind
        // the button instead of the button.
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          // The visual size is the circle; the *target* is never smaller than
          // a thumb. At 32pt the desktop transport button would otherwise fail
          // the minimum touch target on a Windows tablet.
          width: _target,
          height: _target,
          child: Center(
            child: AnimatedScale(
            // A small, quick compression on press. This is the single most
            // important piece of feedback in the product — it is what makes
            // playback feel like it responds to the finger rather than to the
            // audio engine, which may take a moment longer.
            scale: _pressed ? 0.92 : 1.0,
            duration: AppMotion.of(context, AppMotion.instant),
            curve: AppMotion.curve,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.fast),
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(shape: BoxShape.circle, color: fill),
              alignment: Alignment.center,
              child: widget.loading
                  ? SizedBox(
                      width: glyphSize * 0.8,
                      height: glyphSize * 0.8,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation(
                          enabled
                              ? AppColors.textOnAccent
                              : AppColors.textDisabled,
                        ),
                      ),
                    )
                  : AnimatedSwitcher(
                      duration: AppMotion.of(context, AppMotion.fast),
                      child: Icon(
                        widget.isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        // Keyed so the switcher actually cross-fades rather
                        // than treating the two glyphs as one unchanged icon.
                        key: ValueKey(widget.isPlaying),
                        size: glyphSize,
                        color: enabled
                            ? AppColors.textOnAccent
                            : AppColors.textDisabled,
                      ),
                    ),
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip != null) {
      button = HoverTip(message: widget.tooltip!, child: button);
    }

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.isPlaying ? 'Pause' : 'Play',
      excludeSemantics: true,
      child: button,
    );
  }

  /// The hit target, which is never smaller than a thumb even when the circle
  /// is. [PlayButton.small] is 32pt — correct as a piece of desktop chrome, and
  /// 12pt short of the minimum target on a touchscreen Windows device or in the
  /// phone's mini player.
  double get _target => widget.size < AppSizes.minTouchTarget
      ? AppSizes.minTouchTarget
      : widget.size;
}

/// Shuffle, repeat, previous, next, queue, and every other transport control.
///
/// Never filled, never circled. Only the play button gets a shape; these are
/// glyphs that brighten on hover and turn accent when they are on. A row of
/// five filled circles would leave nothing for the eye to land on.
class TransportButton extends StatefulWidget {
  const TransportButton({
    required this.icon,
    required this.onPressed,
    required this.semanticLabel,
    this.size = 40,
    this.iconSize,
    this.active = false,
    this.badge = false,
    this.tooltip,
    this.ink,
    super.key,
  });

  final IconData icon;
  final VoidCallback? onPressed;

  /// Required rather than optional: a transport row is nothing but icons, so
  /// an unlabelled one is invisible to a screen reader.
  final String semanticLabel;

  /// The hit target. Kept at or above [AppSizes.minTouchTarget] on touch.
  final double size;
  final double? iconSize;

  /// True when the mode this button controls is switched on — shuffle running,
  /// repeat set. Turns the glyph accent and shows [badge].
  final bool active;

  /// Draws a dot under the glyph. This is what stops "on" being communicated by
  /// colour alone, which matters for repeat and shuffle specifically: they are
  /// the same icon in both states.
  final bool badge;

  /// Desktop only — hover text. Ignored on touch platforms.
  final String? tooltip;

  /// The colour to draw in, overriding the palette entirely.
  ///
  /// Pass `PosterSurface.inkOf(context)` inside a [PosterField]. Without it the
  /// button draws from [AppColors], and `textSecondary` grey on a saturated
  /// yellow field measures around 2:1 — a control nobody can see. Every state
  /// is then derived from this one colour rather than reaching for the accent,
  /// because Signal Blue on an orange record is not a highlight, it is a clash.
  final Color? ink;

  @override
  State<TransportButton> createState() => _TransportButtonState();
}

class _TransportButtonState extends State<TransportButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final ink = widget.ink;

    final color = ink != null
        ? _posterColor(ink, enabled)
        : !enabled
            ? AppColors.textDisabled
            : widget.active
                ? AppColors.accent
                : _hovered
                    ? AppColors.textPrimary
                    : AppColors.textSecondary;

    Widget button = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: widget.size,
          height: widget.size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedContainer(
                duration: AppMotion.of(context, AppMotion.instant),
                child: Icon(
                  widget.icon,
                  size: widget.iconSize ?? widget.size * 0.55,
                  color: color,
                ),
              ),
              if (widget.active && widget.badge)
                Positioned(
                  bottom: widget.size * 0.12,
                  child: Container(
                    width: 3,
                    height: 3,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: ink ?? AppColors.accent,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    if (widget.tooltip != null) {
      button = HoverTip(message: widget.tooltip!, child: button);
    }

    return Semantics(
      button: true,
      enabled: enabled,
      toggled: widget.active,
      label: widget.semanticLabel,
      excludeSemantics: true,
      child: button,
    );
  }

  /// States derived from one ink, by opacity rather than by hue.
  ///
  /// On a poster there is no second colour to reach for: the "on" state is the
  /// ink at full strength and everything else steps back from it. That is why
  /// [TransportButton.badge] matters more here than on the dark canvas — with
  /// no accent to switch to, the dot is what stops shuffle-on and shuffle-off
  /// being the same glyph at two opacities.
  Color _posterColor(Color ink, bool enabled) {
    if (!enabled) return ink.withValues(alpha: 0.32);
    if (widget.active || _hovered) return ink;
    return ink.withValues(alpha: 0.66);
  }
}

/// The progress line.
///
/// Two pixels of Signal Blue on a dark track, and no thumb until the pointer
/// arrives. A permanent handle on a progress bar reads as a slider — a piece of
/// equipment — where this should read as how far through the song you are.
class ProgressLine extends StatelessWidget {
  const ProgressLine({
    required this.value,
    this.height = 3,
    this.color,
    super.key,
  });

  /// 0..1, or null for indeterminate.
  final double? value;
  final double height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: AppRadii.allPill,
      child: LinearProgressIndicator(
        value: value,
        minHeight: height,
        backgroundColor: AppColors.surfaceRaised,
        valueColor: AlwaysStoppedAnimation(color ?? AppColors.accent),
      ),
    );
  }
}
