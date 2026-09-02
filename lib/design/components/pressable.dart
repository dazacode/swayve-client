import 'package:material_ui/material_ui.dart';

import '../../core/utils/haptics.dart';
import '../theme/music_theme.dart';
import '../tokens/app_motion.dart';
import '../tokens/app_space.dart';

/// Which physical confirmation a [Pressable]'s tap gets.
///
/// Separated from the visual feedback because the two answer different
/// questions. The overlay says *the finger landed here*; the haptic says *the
/// app heard you*, and on a phone in a pocket it is the only one of the two
/// that arrives. The transport buttons and the heart have had one since the
/// product's first phone build; the rows underneath them had none, which made
/// the one gesture people perform most the only one that felt like nothing.
enum PressHaptic {
  /// Nothing. For a control whose own callback already speaks — a row whose
  /// `onTap` opens a menu that buzzes on its way up, say — because two impacts
  /// eighty milliseconds apart read as a stutter rather than as confirmation.
  none,

  /// A light impact. Playing a song, opening a record, following a heading.
  tap,

  /// A selection click. Flipping a filter, a chip, a mode — the same feedback
  /// [Haptics.toggle] gives every other switch in the product.
  toggle,
}

/// Whether a [Pressable] is under a pointer, under a finger, or neither.
///
/// Handed to [Pressable.builder] for the few controls whose *content* moves
/// with the interaction rather than only their background: a track row that
/// swaps its index column for a play glyph, a heading that slides its chevron,
/// a desktop table row that fades its overflow button in. Everything else takes
/// a plain child and lets the overlay do the whole job.
class PressState {
  const PressState({required this.hovered, required this.pressed});

  /// A pointer is over the control.
  ///
  /// Always false on a phone, and that is the entire reason [pressed] exists.
  /// A control whose only feedback is drawn from this flag is a control that,
  /// on the device most people are holding, never gives any.
  final bool hovered;

  /// A finger or a mouse button is down on the control right now.
  final bool pressed;

  /// Either of the two. What a caller wants when it is only choosing between a
  /// resting and a lifted appearance and does not care which input caused it.
  bool get active => hovered || pressed;
}

/// Anything in this product that can be pressed and is not a button.
///
/// Rows, tiles, chips, cards, section headings — the fifty-odd places where a
/// `GestureDetector` was wrapped in a `MouseRegion` and given an
/// `AnimatedContainer` driven by a `_hovered` bool. That arrangement is correct
/// on Windows and is *nothing at all* on a phone: `_hovered` can never become
/// true without a pointer, so the container never changes, so tapping a song
/// did nothing visible until the audio engine got round to making a sound. The
/// tell that this was known is written in `MusicTrackRow` itself, which
/// conceded in a comment that "on a phone `_hovered` can never become true" and
/// then went on driving its only feedback from it.
///
/// So this component exists to hold **one** answer rather than eleven copies of
/// half of one. It draws the resting, hovered and pressed states from
/// `context.music.hoverOverlay` and `context.music.pressOverlay` — the second
/// of which was designed for exactly this, documented in the design system's
/// palette table on both grounds and at both contrast levels, and read by
/// nothing outside `AppButton` until now.
///
/// ## What it draws
///
/// A wash, animated over [AppMotion.instant], and optionally a small
/// compression. Which of the two a caller wants is decided by what is
/// underneath:
///
/// * **A row** is type on the canvas, so a wash behind it is visible and is the
///   right answer. Pass nothing; the overlay is the default.
/// * **A tile or a card** is an opaque cover or a poster field, and a wash
///   drawn *behind* one is a wash nobody can see. Those pass [pressedScale] and
///   suppress the overlay with [overlay] `false`, which is the same 0.97
///   compression `AppButton` and `PlayButton` already use — the one piece of
///   press feedback in this product that predates it.
///
/// ## What it deliberately does not draw
///
/// An Android ripple. `AppButton` does use ink on Android, and it can, because
/// it supplies its own transparent `Material` to splash onto and knows its own
/// corner radius. A row cannot: half the callers here are drawn inside slivers
/// in the desktop shell, which renders screens embedded and outside a
/// `Scaffold`, and an ink response with no `Material` above it throws — the
/// hand-written `_Pressable` in `features/settings/settings_screen.dart`
/// carries that scar in its own comment. Laying a `Material` over every one of
/// fifty rows to get a splash would also put a second hit-testable layer over
/// each of them, which is precisely what breaks the swipe gestures
/// `MusicTrackRow` and the queue sheet depend on. A wash and a haptic say the
/// same thing, cost one widget, and behave identically on all three platforms.
///
/// ## Hover is kept
///
/// The same binary runs on Windows, where the pointer is the primary input and
/// the hover state is load-bearing — it is what reveals a row's overflow button
/// and turns its index column into a play glyph. Both states are tracked here
/// and both are handed to [Pressable.builder], so nothing on the desktop
/// changes except that it now also answers a press.
class Pressable extends StatefulWidget {
  /// The compression a card, a tile or a chip takes on press.
  ///
  /// Three percent, which is the step `AppButton` and `PlayButton` have always
  /// used — small enough that it reads as the surface giving under a finger
  /// rather than as an animation, and the same everywhere so that pressing a
  /// tile and pressing a button feel like the same product.
  static const double cardScale = 0.97;

  /// The ordinary form: a fixed child with a wash drawn behind it.
  const Pressable({
    required Widget this.child,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.borderRadius = AppRadii.allSmall,
    this.padding,
    this.overlay = true,
    this.hoverColor,
    this.pressColor,
    this.pressedScale,
    this.haptic = PressHaptic.tap,
    this.behavior = HitTestBehavior.opaque,
    this.excludeFromSemantics = true,
    this.cursor,
    super.key,
  }) : builder = null;

  /// The form for a control whose content changes with the interaction.
  ///
  /// The builder is called on every state change, so keep it to composing
  /// widgets rather than to work — this runs on hover-enter, hover-exit,
  /// tap-down and tap-up.
  const Pressable.builder({
    required Widget Function(BuildContext context, PressState state)
    this.builder,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.borderRadius = AppRadii.allSmall,
    this.padding,
    this.overlay = true,
    this.hoverColor,
    this.pressColor,
    this.pressedScale,
    this.haptic = PressHaptic.tap,
    this.behavior = HitTestBehavior.opaque,
    this.excludeFromSemantics = true,
    this.cursor,
    super.key,
  }) : child = null;

  final Widget? child;
  final Widget Function(BuildContext context, PressState state)? builder;

  final VoidCallback? onTap;

  /// The phone's route to a context menu. No haptic is fired for it: every
  /// caller's long press opens a menu that speaks for itself on the way up.
  final VoidCallback? onLongPress;

  /// Right-click, on the desktop.
  final VoidCallback? onSecondaryTap;

  /// The corner the wash is clipped to. Matches the row rounding by default;
  /// pass [AppRadii.allLarge] for a card and [AppRadii.allPill] for a chip, or
  /// the wash squares off a shape the rest of the control has rounded.
  final BorderRadius borderRadius;

  /// Padding *inside* the washed box, so the wash covers the row's own gutter
  /// rather than stopping at its text.
  final EdgeInsets? padding;

  /// Whether to draw the wash at all.
  ///
  /// False for anything sitting on opaque artwork, where the wash would be
  /// hidden by the thing it is supposed to be feedback for. Those pass
  /// [pressedScale] instead.
  final bool overlay;

  /// Overrides for the two wash colours.
  ///
  /// Used where the ground's own washes are the wrong ink: inside a
  /// [PosterField] the canvas hover is a white wash, which on a light record's
  /// field is invisible and on a yellow one is a pale smear, so the row lifts
  /// with the poster's own ink instead.
  final Color? hoverColor;
  final Color? pressColor;

  /// How far the control compresses on press. Null for none.
  final double? pressedScale;

  final PressHaptic haptic;
  final HitTestBehavior behavior;

  /// Defaults to true, unlike `GestureDetector`'s own.
  ///
  /// Every caller in this pass annotates itself with a `Semantics` node that
  /// carries the label *and* the tap — because `excludeSemantics` returns
  /// before visiting the subtree, so an action left down here never reaches the
  /// tree at all. Left in, this detector would add a second unlabelled tappable
  /// node around the labelled one and a screen reader would announce two
  /// buttons where there is one.
  final bool excludeFromSemantics;

  /// Overrides the pointer cursor. Defaults to a click cursor when there is
  /// anything to press and the plain arrow when there is not.
  final MouseCursor? cursor;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _hovered = false;
  bool _pressed = false;

  /// Whether there is anything at all to press.
  ///
  /// A row with no `onTap` still gets a cursor and a wash today if it has a
  /// long press or a right-click, because both are things that can be done to
  /// it; a row handed none of the three is inert and is drawn as such.
  bool get _enabled =>
      widget.onTap != null ||
      widget.onLongPress != null ||
      widget.onSecondaryTap != null;

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  /// The haptic fires here rather than inside the callback, so that the
  /// confirmation is felt on the tap and not after whatever the tap started has
  /// finished deciding what it is doing.
  void _handleTap() {
    switch (widget.haptic) {
      case PressHaptic.none:
        break;
      case PressHaptic.tap:
        Haptics.tap();
      case PressHaptic.toggle:
        Haptics.toggle();
    }
    widget.onTap!.call();
  }

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    // A control that loses its callbacks while a pointer is inside it would
    // otherwise stay drawn as hovered for as long as the pointer stays put —
    // there is no exit event coming, because the pointer has not moved.
    final state = PressState(
      hovered: _hovered && _enabled,
      pressed: _pressed && _enabled,
    );

    var child = widget.builder?.call(context, state) ?? widget.child!;

    if (widget.overlay) {
      child = AnimatedContainer(
        duration: AppMotion.of(context, AppMotion.instant),
        curve: AppMotion.curve,
        padding: widget.padding,
        decoration: BoxDecoration(
          color: state.pressed
              ? (widget.pressColor ?? music.pressOverlay)
              : state.hovered
              ? (widget.hoverColor ?? music.hoverOverlay)
              : Colors.transparent,
          borderRadius: widget.borderRadius,
        ),
        child: child,
      );
    } else if (widget.padding != null) {
      child = Padding(padding: widget.padding!, child: child);
    }

    if (widget.pressedScale != null) {
      child = AnimatedScale(
        scale: state.pressed ? widget.pressedScale! : 1.0,
        duration: AppMotion.of(context, AppMotion.instant),
        curve: AppMotion.curve,
        child: child,
      );
    }

    return MouseRegion(
      cursor:
          widget.cursor ??
          (_enabled ? SystemMouseCursors.click : SystemMouseCursors.basic),
      onEnter: (_) => _setHovered(true),
      onExit: (_) => _setHovered(false),
      child: GestureDetector(
        onTap: widget.onTap == null ? null : _handleTap,
        // Tap-down is wired whenever *anything* can be pressed rather than only
        // when there is an `onTap`, because a long press is also a press and a
        // row that stays inert for the second it takes to open a menu reads as
        // one that did not notice. The arena cancels the tap when the long
        // press wins, which fires `onTapCancel` and releases the wash.
        onTapDown: _enabled ? (_) => _setPressed(true) : null,
        onTapUp: _enabled ? (_) => _setPressed(false) : null,
        onTapCancel: _enabled ? () => _setPressed(false) : null,
        onLongPress: widget.onLongPress,
        onSecondaryTap: widget.onSecondaryTap,
        behavior: widget.behavior,
        excludeFromSemantics: widget.excludeFromSemantics,
        child: child,
      ),
    );
  }
}
