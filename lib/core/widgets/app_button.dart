import 'dart:math' as math;

// Named individually rather than imported wholesale. The render-layer types
// `_TouchTarget` needs are not among the handful `widgets.dart` re-exports —
// `RenderBox` and `BoxConstraints` are, these three are not — and pulling in
// the whole library would put a second declaration of a great many names
// alongside the ones material_ui already publishes.
import 'package:flutter/rendering.dart'
    show BoxHitTestResult, BoxParentData, RenderShiftedBox;
// Named for the same reason, and only for the three chords [_Focusable] binds.
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../design/design.dart';
import '../utils/touch.dart';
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
    AppButtonSize.small => const EdgeInsets.symmetric(
      horizontal: AppSpace.sm,
      vertical: AppSpace.xs,
    ),
    AppButtonSize.medium => const EdgeInsets.symmetric(
      horizontal: AppSpace.md,
      vertical: AppSpace.sm,
    ),
    AppButtonSize.large => const EdgeInsets.symmetric(
      horizontal: AppSpace.lg,
      vertical: AppSpace.md,
    ),
  };

  double get _iconSize => switch (widget.size) {
    AppButtonSize.small => 16,
    AppButtonSize.medium => 18,
    AppButtonSize.large => 20,
  };

  /// The label, at each size.
  ///
  /// [AppType.control] is the button's own voice — it exists for exactly this,
  /// the sentence-case label on a control — so the medium button is that token
  /// unaltered and the other two step off it. Small takes the metadata size at
  /// the control's weight rather than [AppType.caption], which is a third
  /// smaller again and would read as a footnote inside a button; large takes
  /// [AppType.title], which is the size Material's own buttons are set at in
  /// `AppTheme`.
  TextStyle get _textStyle => switch (widget.size) {
    AppButtonSize.small => AppType.metadata.copyWith(
      fontWeight: FontWeight.w600,
      color: _foreground,
    ),
    AppButtonSize.medium => AppType.control.copyWith(color: _foreground),
    AppButtonSize.large => AppType.title.copyWith(color: _foreground),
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
      AppButtonVariant.danger =>
        _hovered
            ? context.music.negative.withValues(alpha: 0.18)
            : Colors.transparent,
    };
  }

  Border? get _border => switch (widget.variant) {
    AppButtonVariant.secondary => Border.all(color: context.music.divider),
    AppButtonVariant.danger => Border.all(
      color: context.music.negative.withValues(alpha: 0.5),
    ),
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
        borderRadius: AppRadii.allSmall,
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
            const SizedBox(width: AppSpace.xs),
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
      // Not excluding the children, so the gesture detector's own action
      // survives on the merged node -- the trap `_SearchButton` in
      // `app/shell/desktop_top_bar.dart` records. [_Focusable] contributes
      // `focusable` and `focused` into the same node, which is what lets a
      // screen reader say where the keyboard is.
      child: _Focusable(
        enabled: _enabled,
        onPressed: widget.onPressed,
        radius: AppRadii.small,
        child: AppTouch.isPhone
            ? _touchable(context, child)
            : _pointable(child),
      ),
    );
  }

  /// What a cursor gets, which is what this button has always been.
  ///
  /// Lifted into a method unchanged rather than rewritten: the Windows build is
  /// finished, and the only safe way to add a second arrangement is for the
  /// first one to still be the same widgets in the same order.
  Widget _pointable(Widget child) {
    return MouseRegion(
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
    );
  }

  /// What a thumb gets.
  ///
  /// No [MouseRegion], and not merely because there is no mouse: `_hovered` is
  /// what several variants change colour on, and a state a finger can never
  /// enter is a state that would simply never fire. It is left at false, which
  /// is the resting appearance — identical to the desktop button nobody is
  /// pointing at.
  ///
  /// What takes its place differs by phone, because the two platforms do not
  /// agree about what a press looks like. Android ripples. Apple darkens and
  /// holds, and keeps the 0.97 scale — driven from tap-down, which it already
  /// was, so the difference on iOS is only that hover has stopped being asked
  /// about.
  ///
  /// Either way the button drawn is the same [child] at the same size. The one
  /// thing [_TouchTarget] changes is how far outside it a thumb can land and
  /// still count.
  Widget _touchable(BuildContext context, Widget child) {
    return _TouchTarget(
      minSize: Size.square(AppTouch.minTarget),
      child: AppTouch.usesInk ? _inked(context, child) : _scaled(child),
    );
  }

  /// The Android press: a ripple, over the top of the button rather than
  /// underneath it.
  ///
  /// The obvious build — [InkWell] wrapping the button — is the one that does
  /// not work, and it fails silently. Ink is painted onto the nearest
  /// [Material], which is *behind* the widget that asked for it, so on the
  /// filled variants the splash spreads perfectly and is hidden by the button's
  /// own opaque fill; only `ghost` and `danger`, which happen to be
  /// transparent, would ever have shown anything. So the ink is laid over the
  /// drawing instead, on a transparent [Material] of its own inside a [Stack],
  /// which is also what makes it the thing hit tests reach.
  ///
  /// That [Material] is supplied here rather than assumed, and that is not
  /// defensive coding. This repo already has a hand-written `_Pressable` in
  /// `features/settings/settings_screen.dart` whose comment records why: the
  /// desktop shell renders screens embedded, outside a `Scaffold`, and an ink
  /// response with no `Material` above it throws. A button is placed by
  /// whoever is using it and can assume nothing about its ancestors, so it
  /// brings its own — [MaterialType.transparency] paints nothing and exists
  /// only to be a surface for ink.
  Widget _inked(BuildContext context, Widget child) {
    final music = context.music;
    return Stack(
      children: [
        child,
        Positioned.fill(
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: _enabled ? widget.onPressed : null,
              // Clipped to the button's own corner, or the splash squares off
              // the six points the fill is rounded by.
              borderRadius: AppRadii.allSmall,
              splashColor: music.pressOverlay,
              highlightColor: music.hoverOverlay,
            ),
          ),
        ),
      ],
    );
  }

  /// The Apple press: the fill steps to `accentPressed` and the whole control
  /// shrinks by three percent, both from tap-down.
  Widget _scaled(Widget child) {
    return GestureDetector(
      onTapDown: _enabled ? (_) => setState(() => _pressed = true) : null,
      onTapUp: _enabled ? (_) => setState(() => _pressed = false) : null,
      onTapCancel: _enabled ? () => setState(() => _pressed = false) : null,
      onTap: _enabled ? widget.onPressed : null,
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1,
        duration: AppMotion.fast,
        child: child,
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
  bool _pressed = false;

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

    // The drawn button, which is the same on every platform and at exactly the
    // same size. Everything below only decides what wraps it.
    final disc = AnimatedContainer(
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
    );

    // A transport button is 40 across by default and the toolbar ones are
    // smaller again — comfortable under a cursor, and under the floor a thumb
    // needs. This is the control the whole touch pass exists for.
    Widget button = AppTouch.isPhone
        ? _touchable(context, disc, enabled: enabled)
        : _pointable(disc, enabled: enabled);

    // The hover popup is skipped on real Windows: it is what corrupts the
    // accessibility tree until the process crashes, see
    // AppPlatform.isWindowsDevice. Narrator still gets the words, carried on
    // the semantics node's own tooltip property instead of the widget that
    // triggers the bug.
    final onWindows = AppPlatform.isWindowsDevice;
    if (widget.tooltip != null && !onWindows) {
      button = Tooltip(message: widget.tooltip!, child: button);
    }

    button = _Focusable(
      enabled: enabled,
      onPressed: widget.onPressed,
      // A disc, so the ring that follows it is one too.
      radius: AppRadii.pill,
      child: button,
    );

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

  /// The pointer build, unchanged — see [_AppButtonState._pointable].
  Widget _pointable(Widget disc, {required bool enabled}) {
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(onTap: widget.onPressed, child: disc),
    );
  }

  /// The finger build, and the same split as [AppButton]: a ripple on Android,
  /// laid over the disc on a [Material] of its own; a tap-down scale on Apple,
  /// which this control had no equivalent of at all — hover was its only
  /// feedback, and hover is a thing a phone does not have. Both grow to
  /// [AppTouch.minTarget] to hit while staying [AppIconButton.size] to look at.
  Widget _touchable(
    BuildContext context,
    Widget disc, {
    required bool enabled,
  }) {
    final music = context.music;
    return _TouchTarget(
      minSize: Size.square(AppTouch.minTarget),
      child: AppTouch.usesInk
          ? Stack(
              children: [
                disc,
                Positioned.fill(
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkResponse(
                      onTap: widget.onPressed,
                      // Unbounded and circular, sized to the disc rather than
                      // to the grown hit area — a ripple that filled the target
                      // would be visibly wider than the thing that was pressed.
                      radius: widget.size / 2,
                      splashColor: music.pressOverlay,
                      highlightColor: music.hoverOverlay,
                    ),
                  ),
                ),
              ],
            )
          : GestureDetector(
              onTapDown: enabled
                  ? (_) => setState(() => _pressed = true)
                  : null,
              onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
              onTapCancel: enabled
                  ? () => setState(() => _pressed = false)
                  : null,
              onTap: widget.onPressed,
              child: AnimatedScale(
                scale: _pressed ? 0.97 : 1,
                duration: AppMotion.fast,
                child: disc,
              ),
            ),
    );
  }
}

/// Makes a control at least [minSize] to *hit* without making it any larger to
/// look at.
///
/// The floor is 44 on Apple and 48 on Android, and the numbers are about the
/// blunt instrument doing the pressing rather than about the drawing: a thumb
/// lands within roughly a centimetre of where it aimed, so a 40-point transport
/// button is not a small button, it is a button that is missed. Growing what is
/// drawn instead would be the wrong fix — an 18-point glyph is 18 points
/// because that is how loud it should be, and the transport row is spaced to
/// the discs it contains.
///
/// The rejected alternative was a transparent [Padding] with the tap handler
/// moved outside it. It grows the hit area correctly and then costs the ripple:
/// with the ink on the outside the splash spreads over the padding as well, so
/// on Android the feedback is visibly bigger than the control, and with the ink
/// on the inside a tap in the padding fires nothing. Two gesture handlers, one
/// inside and one out, is worse again — both enter the arena and the tap can be
/// delivered twice.
///
/// So the extra area is reported by the render object and hits landing in it
/// are forwarded to the child's centre, which leaves exactly one tappable
/// widget with exactly one appearance. This is what Flutter's own
/// `MaterialTapTargetSize.padded` does for the stock buttons, for the same
/// reason; those buttons are not usable here because these two are full
/// reimplementations that state their own fill, radius and type.
/// Makes a control reachable by keyboard, and shows when it has been reached.
///
/// Every button in this product could be clicked and none of them could be
/// tabbed to, which is a gap worth naming precisely: it is not a missing
/// nicety, it is the control being invisible to a whole class of input. It
/// went unnoticed because the two platforms this app grew up on hide it.
/// A phone has no focus at all, and on Windows a mouse is assumed hard enough
/// that nobody reached for Tab.
///
/// macOS is where it stops being possible to miss. **Full Keyboard Access** is
/// a system setting there — System Settings > Keyboard > Keyboard navigation —
/// and with it on the OS tabs between every control and draws a ring around
/// the one it lands on. An app whose controls cannot take focus does not merely
/// lack a feature under that switch; it visibly fails to participate in
/// something the rest of the machine is doing. VoiceOver navigates by focus
/// too, and `PRODUCT.md` already commits to respecting it.
///
/// None of which makes this a Mac feature. Windows and Linux gain exactly as
/// much, an iPad with a Magic Keyboard gains it, and that is why there is no
/// platform test anywhere below: a device with no keyboard simply never focuses
/// anything, and the ring never draws. Cheaper than asking which OS this is,
/// and correct on the one that changes its mind when a keyboard is attached.
///
/// The ring is drawn *outside* the control's own box, in a [Stack] that does
/// not clip, so gaining focus moves nothing on the screen. It follows the
/// precedent the onboarding page bars set: a hairline in the accent, at the
/// control's own corner radius plus the gap. The accent is right here despite
/// rule 8 rationing it — a focus ring is transient, it is only ever on the one
/// control the keyboard is on, and it is the colour the platform itself uses
/// for exactly this.
class _Focusable extends StatefulWidget {
  const _Focusable({
    required this.enabled,
    required this.onPressed,
    required this.radius,
    required this.child,
  });

  final bool enabled;
  final VoidCallback? onPressed;

  /// The corner radius of the control underneath. The ring takes this plus
  /// [_ringGap], so the two curves stay concentric instead of the ring cutting
  /// across a corner it is supposed to be following.
  final double radius;

  final Widget child;

  /// Between the control and the ring. Enough to read as a ring around
  /// something rather than as a border on it.
  static const double _ringGap = 2;

  static const double _ringWidth = 2;

  @override
  State<_Focusable> createState() => _FocusableState();
}

class _FocusableState extends State<_Focusable> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return FocusableActionDetector(
      // A disabled button is not somewhere the keyboard should be able to
      // stop. This is the same question the tap path asks, so the two cannot
      // disagree about whether the control is live.
      enabled: widget.enabled,
      onShowFocusHighlight: (focused) {
        if (focused != _focused) setState(() => _focused = focused);
      },
      // Spelled out rather than left to the defaults `WidgetsApp` installs.
      // Space is the one that matters: it is what a Mac and Windows both
      // expect on a focused button, and it is *not* in every default map.
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onPressed?.call();
            return null;
          },
        ),
      },
      child: Stack(
        // The ring hangs outside the child's box. Clipping it would put it
        // back on the border and change the control's size when it focused.
        clipBehavior: Clip.none,
        children: [
          widget.child,
          if (_focused)
            Positioned(
              left: -_Focusable._ringGap,
              top: -_Focusable._ringGap,
              right: -_Focusable._ringGap,
              bottom: -_Focusable._ringGap,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: music.accent,
                      width: _Focusable._ringWidth,
                    ),
                    borderRadius: BorderRadius.circular(
                      widget.radius + _Focusable._ringGap,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TouchTarget extends SingleChildRenderObjectWidget {
  const _TouchTarget({required this.minSize, super.child});

  final Size minSize;

  @override
  _RenderTouchTarget createRenderObject(BuildContext context) =>
      _RenderTouchTarget(minSize: minSize);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTouchTarget renderObject,
  ) {
    renderObject.minSize = minSize;
  }
}

class _RenderTouchTarget extends RenderShiftedBox {
  _RenderTouchTarget({required Size minSize, RenderBox? child})
    : _minSize = minSize,
      super(child);

  Size get minSize => _minSize;
  Size _minSize;
  set minSize(Size value) {
    if (_minSize == value) return;
    _minSize = value;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final child = this.child;
    if (child == null) return 0;
    return math.max(child.getMinIntrinsicWidth(height), minSize.width);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final child = this.child;
    if (child == null) return 0;
    return math.max(child.getMaxIntrinsicWidth(height), minSize.width);
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    final child = this.child;
    if (child == null) return 0;
    return math.max(child.getMinIntrinsicHeight(width), minSize.height);
  }

  @override
  double computeMaxIntrinsicHeight(double width) {
    final child = this.child;
    if (child == null) return 0;
    return math.max(child.getMaxIntrinsicHeight(width), minSize.height);
  }

  Size _sizeFor(Size childSize, BoxConstraints constraints) =>
      constraints.constrain(
        Size(
          math.max(childSize.width, minSize.width),
          math.max(childSize.height, minSize.height),
        ),
      );

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return Size.zero;
    return _sizeFor(child.getDryLayout(constraints), constraints);
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = Size.zero;
      return;
    }
    // The child is laid out against our own constraints untouched, so an
    // `expand: true` button still fills the row it is in and a small one still
    // measures itself. Only the box around it is widened.
    child.layout(constraints, parentUsesSize: true);
    size = _sizeFor(child.size, constraints);
    final childParentData = child.parentData! as BoxParentData;
    childParentData.offset = Alignment.center.alongOffset(
      size - child.size as Offset,
    );
  }

  /// A press anywhere in the grown box counts as a press on the child.
  ///
  /// [RenderShiftedBox] would hit-test the child where the finger actually
  /// landed and miss whenever that was in the margin, which would make this
  /// widget a no-op with extra layout attached. Forcing the position to the
  /// child's centre is what turns the margin into part of the control — and it
  /// is also what makes an Android ripple started from the margin spread from
  /// the middle of the disc rather than from its edge.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    if (super.hitTest(result, position: position)) return true;

    final child = this.child;
    if (child == null) return false;
    final center = child.size.center(Offset.zero);
    return result.addWithRawTransform(
      transform: MatrixUtils.forceToPoint(center),
      position: center,
      hitTest: (result, position) => child.hitTest(result, position: center),
    );
  }
}
