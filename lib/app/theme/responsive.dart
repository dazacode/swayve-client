import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// Layout size buckets derived from [AppBreakpoints].
enum ScreenSize { compact, medium, expanded, wide }

extension ScreenSizeX on ScreenSize {
  bool get isCompact => this == ScreenSize.compact;
  bool get isAtLeastMedium => index >= ScreenSize.medium.index;
  bool get isAtLeastExpanded => index >= ScreenSize.expanded.index;
  bool get isAtLeastWide => index >= ScreenSize.wide.index;
}

/// Responsive helpers built on the token breakpoints.
///
/// Screens ask for a [ScreenSize] instead of comparing raw pixel widths, which
/// keeps breakpoint decisions consistent across the app.
abstract final class Responsive {
  static ScreenSize of(BuildContext context) =>
      fromWidth(MediaQuery.sizeOf(context).width);

  static ScreenSize fromWidth(double width) {
    if (width >= AppBreakpoints.lg) return ScreenSize.wide;
    if (width >= AppBreakpoints.md) return ScreenSize.expanded;
    if (width >= AppBreakpoints.sm) return ScreenSize.medium;
    return ScreenSize.compact;
  }

  /// Horizontal page padding that grows with the viewport.
  static double pagePadding(ScreenSize size) => switch (size) {
        ScreenSize.compact => AppSpacing.lg,
        ScreenSize.medium => AppSpacing.xl,
        ScreenSize.expanded => AppSpacing.xxl,
        ScreenSize.wide => AppSpacing.xxxl,
      };

  /// Number of columns for an artwork grid at the given content width.
  static int gridColumns(double contentWidth) {
    final columns = (contentWidth / AppSizes.gridMinTileWidth).floor();
    return columns.clamp(2, 8);
  }

  const Responsive._();
}

/// Picks between a compact (phone) and expanded (desktop) subtree.
///
/// Used at the top of screens that need genuinely different layouts rather
/// than a stretched version of the same one.
class ResponsiveLayout extends StatelessWidget {
  const ResponsiveLayout({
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
    final size = Responsive.of(context);
    if (size.isAtLeastExpanded) return expanded(context);
    if (size == ScreenSize.medium && medium != null) return medium!(context);
    return compact(context);
  }
}
