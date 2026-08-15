import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../app/theme/tokens.dart';
import '../../design/theme/music_theme.dart';
import 'adaptive.dart';

enum AppButtonVariant { primary, secondary, ghost, danger }

enum AppButtonSize { small, medium, large }

/// The app's only button.
///
/// Variants and sizes are enumerated rather than free-form so that no screen
/// invents its own padding or colour.
class AppButton extends StatefulWidget {
  const AppButton({
    required this.label,
    this.onPressed,
    this.icon,
    this.variant = AppButtonVariant.primary,
    this.size = AppButtonSize.medium,
    this.expand = false,
    this.busy = false,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final AppButtonVariant variant;
  final AppButtonSize size;
  final bool expand;
  final bool busy;

  @override
  State<AppButton> createState() => _AppButtonState();
}

class _AppButtonState extends State<AppButton> {
  bool _hovered = false;
  bool _pressed = false;

  bool get _enabled => widget.onPressed != null && !widget.busy;

  EdgeInsets get _padding => switch (widget.size) {
        AppButtonSize.small =>
          const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
        AppButtonSize.medium =>
          const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.md),
        AppButtonSize.large =>
          const EdgeInsets.symmetric(horizontal: AppSpacing.xl, vertical: AppSpacing.lg),
      };

  double get _iconSize => switch (widget.size) {
        AppButtonSize.small => 16,
        AppButtonSize.medium => 18,
        AppButtonSize.large => 20,
      };

  TextStyle get _textStyle => switch (widget.size) {
        AppButtonSize.small => AppText.caption.copyWith(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: _foreground,
          ),
        AppButtonSize.medium => AppText.label.copyWith(color: _foreground),
        AppButtonSize.large => AppText.titleSm.copyWith(color: _foreground),
      };

  Color get _foreground {
    if (!_enabled) return context.music.textDisabled;
    return switch (widget.variant) {
      // `onAccent` rather than white. The primary variant is filled with the
      // accent, and the accent is taken from the record playing, so white was
      // only ever right for the blues and reds — it disappears on a yellow
      // sleeve. The theme computes a readable ink per accent; use it.
      AppButtonVariant.primary => context.music.onAccentField,
      AppButtonVariant.secondary => context.music.textPrimary,
      AppButtonVariant.ghost => context.music.textSecondary,
      AppButtonVariant.danger => context.music.negative,
    };
  }

  Color get _background {
    if (!_enabled) return context.music.surfaceRaised.withValues(alpha: 0.5);
    return switch (widget.variant) {
      AppButtonVariant.primary =>
        _pressed ? context.music.accentPressed : context.music.accentField,
      AppButtonVariant.secondary =>
        _hovered ? context.music.dividerStrong : context.music.surfaceRaised,
      AppButtonVariant.ghost =>
        _hovered ? context.music.hoverOverlay : Colors.transparent,
      AppButtonVariant.danger => _hovered
          ? context.music.negative.withValues(alpha: 0.18)
          : Colors.transparent,
    };
  }

  Border? get _border => switch (widget.variant) {
        AppButtonVariant.secondary => Border.all(color: context.music.divider),
        AppButtonVariant.danger =>
          Border.all(color: context.music.negative.withValues(alpha: 0.5)),
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final child = AnimatedContainer(
      duration: AppMotion.fast,
      curve: AppMotion.curve,
      padding: _padding,
      decoration: BoxDecoration(
        color: _background,
        // The same 6pt the design system's `FilledButton` uses. This was a full
        // pill, so a button drew a different shape depending on which of the two
        // systems the screen happened to be built against.
        borderRadius: AppRadius.allXs,
        border: _border,
        // No hover glow. `_background` already steps a shade lighter on hover,
        // which is quieter, costs nothing to render, and is the whole of the
        // feedback this control needs.
      ),
      child: Row(
        mainAxisSize: widget.expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (widget.busy)
            AdaptiveSpinner(size: _iconSize, color: _foreground)
          else if (widget.icon != null)
            Icon(widget.icon, size: _iconSize, color: _foreground),
          if (widget.busy || widget.icon != null)
            const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              widget.label,
              style: _textStyle,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
        ],
      ),
    );

    return Semantics(
      button: true,
      enabled: _enabled,
      label: widget.label,
      child: MouseRegion(
        cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTapDown: _enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: _enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: _enabled ? () => setState(() => _pressed = false) : null,
          onTap: _enabled ? widget.onPressed : null,
          child: AnimatedScale(
            scale: _pressed ? 0.97 : 1,
            duration: AppMotion.fast,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Circular icon-only button used for playback transport and toolbars.
class AppIconButton extends StatefulWidget {
  const AppIconButton({
    required this.icon,
    this.onPressed,
    this.size = 40,
    this.iconSize,
    this.filled = false,
    this.tooltip,
    this.color,
    this.toggled,
    super.key,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final double size;
  final double? iconSize;
  final bool filled;
  final String? tooltip;
  final Color? color;

  /// On/off state for buttons that are switches rather than actions — shuffle,
  /// repeat. Announced to assistive technology; null for ordinary buttons.
  final bool? toggled;

  @override
  State<AppIconButton> createState() => _AppIconButtonState();
}

class _AppIconButtonState extends State<AppIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final enabled = widget.onPressed != null;
    final fg = !enabled
        ? music.textDisabled
        : widget.filled
            // Filled means filled with the accent's field, so the glyph on top
            // is that field's own ink rather than a fixed white — see
            // AppButton.
            ? music.onAccentField
            : (widget.color ??
                (_hovered ? music.textPrimary : music.textSecondary));

    Widget button = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: AppMotion.fast,
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: widget.filled
                ? (enabled ? music.accentField : music.surfaceRaised)
                : (_hovered ? music.hoverOverlay : Colors.transparent),
          ),
          child: Icon(
            widget.icon,
            size: widget.iconSize ?? widget.size * 0.5,
            color: fg,
          ),
        ),
      ),
    );

    // The hover popup is skipped on real Windows: it is what corrupts the
    // accessibility tree until the process crashes, see
    // AppPlatform.isWindowsDevice. Narrator still gets the words, carried on
    // the semantics node's own tooltip property instead of the widget that
    // triggers the bug.
    final onWindows = AppPlatform.isWindowsDevice;
    if (widget.tooltip != null && !onWindows) {
      button = Tooltip(message: widget.tooltip!, child: button);
    }

    // One merged node rather than the tooltip's and the button's separately,
    // so a screen reader announces "Shuffle on, button" in a single breath.
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: enabled,
        toggled: widget.toggled,
        tooltip: onWindows ? widget.tooltip : null,
        child: button,
      ),
    );
  }
}
