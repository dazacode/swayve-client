import 'package:flutter/widgets.dart';

import 'app_space.dart';

/// How much room there is, as a name rather than a number.
///
/// Layout decisions branch on this, never on a raw pixel width, so that two
/// screens can't quietly disagree about where "wide" starts.
enum Breakpoint {
  /// A phone.
  compact,

  /// A large phone in landscape, a small tablet, or a desktop window that has
  /// been dragged narrow.
  medium,

  /// A tablet, or an ordinary desktop window.
  expanded,

  /// A maximised window on a 1080p or 1440p display.
  wide,

  /// A 4K or ultrawide display, where the constraint stops being room and
  /// starts being how far the eye should have to travel.
  ultrawide;

  bool get isCompact => this == Breakpoint.compact;
  bool get isAtLeastMedium => index >= Breakpoint.medium.index;
  bool get isAtLeastExpanded => index >= Breakpoint.expanded.index;
  bool get isAtLeastWide => index >= Breakpoint.wide.index;
  bool get isUltrawide => this == Breakpoint.ultrawide;
}

/// How the user is most likely driving the interface.
///
/// Separate from [Breakpoint] on purpose. A Windows tablet is a touch device at
/// a desktop size, and a desktop window dragged to phone width is still a mouse
/// — the two questions have different answers and controls need to size
/// themselves on input, not on width. Hit targets and hover affordances read
/// this; layout reads the breakpoint.
enum InputMode { touch, pointer }

/// Responsive helpers.
abstract final class Layout {
  static const _mediumFrom = 600.0;
  static const _expandedFrom = 900.0;
  static const _wideFrom = 1280.0;
  static const _ultrawideFrom = 1800.0;

  static Breakpoint of(BuildContext context) =>
      fromWidth(MediaQuery.sizeOf(context).width);

  static Breakpoint fromWidth(double width) {
    if (width >= _ultrawideFrom) return Breakpoint.ultrawide;
    if (width >= _wideFrom) return Breakpoint.wide;
    if (width >= _expandedFrom) return Breakpoint.expanded;
    if (width >= _mediumFrom) return Breakpoint.medium;
    return Breakpoint.compact;
  }

  /// Whether this device is being driven by a pointer.
  ///
  /// Read from the navigation mode the platform reports rather than from the
  /// OS name, so a Windows machine in tablet mode and an Android device with a
  /// mouse both answer honestly.
  static InputMode inputOf(BuildContext context) {
    final touch = MediaQuery.maybeOf(context)?.navigationMode;
    return touch == NavigationMode.directional
        ? InputMode.pointer
        : (_isTouchWidth(context) ? InputMode.touch : InputMode.pointer);
  }

  static bool _isTouchWidth(BuildContext context) =>
      MediaQuery.maybeOf(context)?.size.shortestSide != null &&
      MediaQuery.sizeOf(context).shortestSide < _expandedFrom;

  /// The horizontal gutter for a page at this size.
  static double gutter(Breakpoint breakpoint) => switch (breakpoint) {
        Breakpoint.compact => AppSpace.md,
        Breakpoint.medium => AppSpace.lg,
        Breakpoint.expanded => AppSpace.xl,
        Breakpoint.wide => AppSpace.xl,
        Breakpoint.ultrawide => AppSpace.xxl,
      };

  /// How many columns an artwork grid gets for a given content width.
  ///
  /// Derived from a minimum tile size rather than fixed per breakpoint, so a
  /// window dragged to an odd width still produces an even grid.
  static int gridColumns(double contentWidth) {
    final columns = (contentWidth / AppSizes.gridMinTile).floor();
    return columns.clamp(2, 10);
  }

  /// The widest the content region should be allowed to grow.
  ///
  /// On an ultrawide display, letting a track table run the full 3440px means
  /// the title is a foot away from the duration. Content stops; the canvas
  /// keeps going.
  ///
  /// The cap starts one breakpoint earlier than it used to: an ordinary
  /// maximised window on a 1440p or a scaled-down 4K display already sits in
  /// [Breakpoint.wide], and leaving it unclamped stretched every grid and list
  /// on it edge to edge — "giant stretched UI elements" rather than the
  /// "intentional whitespace" a large monitor should get. [Breakpoint.wide]
  /// and [Breakpoint.ultrawide] each get their own ceiling rather than sharing
  /// one, so the step between them still reads as *more room*, not a wall.
  static double maxContentWidth(Breakpoint breakpoint) => switch (breakpoint) {
        Breakpoint.ultrawide => 1600.0,
        Breakpoint.wide => 1400.0,
        _ => double.infinity,
      };

  const Layout._();
}

/// Chooses between two subtrees by breakpoint.
///
/// For screens that need a genuinely different layout rather than the same one
/// stretched. If the difference is only a number, pass the number instead of
/// building two trees.
class ResponsiveBuilder extends StatelessWidget {
  const ResponsiveBuilder({
    required this.compact,
    required this.expanded,
    this.medium,
    super.key,
  });

  final WidgetBuilder compact;
  final WidgetBuilder? medium;
  final WidgetBuilder expanded;

  @override
  Widget build(BuildContext context) {
    final breakpoint = Layout.of(context);
    if (breakpoint.isAtLeastExpanded) return expanded(context);
    if (breakpoint == Breakpoint.medium && medium != null) {
      return medium!(context);
    }
    return compact(context);
  }
}
