import 'package:flutter/widgets.dart';

/// Motion.
///
/// The product should feel immediate. Every duration here is short enough that
/// the animation reads as the interface *responding* rather than as something
/// being performed for you — a control that takes 400ms to acknowledge a tap
/// feels slower than one that takes none at all, however smooth the curve.
///
/// Motion earns its place by communicating state or hierarchy. Nothing animates
/// merely because it can.
abstract final class AppMotion {
  /// Press feedback, hover, colour changes. Effectively instant, but not a
  /// hard cut.
  static const instant = Duration(milliseconds: 100);

  /// Icon swaps, small reveals, selection moving.
  static const fast = Duration(milliseconds: 160);

  /// The default. Page content arriving, a sheet settling, a size change.
  static const standard = Duration(milliseconds: 220);

  /// The longest thing in the product: the mini player opening into Now
  /// Playing, and nothing else without a reason.
  static const expressive = Duration(milliseconds: 320);

  /// Decelerating, with no overshoot. Weighted rather than bouncy.
  static const curve = Curves.easeOutCubic;

  /// For something entering from off screen, where a slightly harder stop
  /// reads as the element having mass.
  static const entrance = Curves.easeOutQuint;

  /// For something leaving. Accelerating out is faster to the eye than
  /// decelerating out, and a dismissal should not linger.
  static const exit = Curves.easeInCubic;

  /// Honours the platform's "reduce motion" setting.
  ///
  /// Returns [Duration.zero] when the user has asked for less animation, which
  /// makes every [AnimatedContainer] and [AnimatedSwitcher] in the app cut
  /// straight to its end state. Accessibility guidance is explicit that motion
  /// must be reducible, and threading a flag through every widget by hand is
  /// how that gets forgotten in half of them.
  static Duration of(BuildContext context, Duration duration) {
    return MediaQuery.maybeDisableAnimationsOf(context) ?? false
        ? Duration.zero
        : duration;
  }

  const AppMotion._();
}
