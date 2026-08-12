import 'package:flutter/material.dart';

import '../../app/theme/platform.dart';
import '../../app/theme/responsive.dart';
import '../../app/theme/tokens.dart';

/// Standard page frame: a large title, optional actions, and a body that gets
/// responsive horizontal padding.
///
/// Every top-level screen uses it so headings, gutters and scroll behaviour are
/// identical throughout the app.
class AppPage extends StatelessWidget {
  const AppPage({
    required this.title,
    required this.body,
    this.subtitle,
    this.actions = const [],
    this.leading,
    this.padBody = true,
    super.key,
  });

  final String title;
  final String? subtitle;
  final Widget body;
  final List<Widget> actions;
  final Widget? leading;

  /// Set false when the body manages its own horizontal padding (grids that
  /// bleed to the edge, for example).
  final bool padBody;

  @override
  Widget build(BuildContext context) {
    final size = Responsive.of(context);
    final gutter = Responsive.pagePadding(size);

    // iOS shrinks a large title into the navigation bar as the page scrolls;
    // the title is never simply static at the top. Doing it here means every
    // screen gets the behaviour without knowing about it.
    if (AppPlatform.isCupertino && !size.isAtLeastExpanded) {
      return _CupertinoPage(
        title: title,
        subtitle: subtitle,
        actions: actions,
        leading: leading,
        gutter: gutter,
        padBody: padBody,
        body: body,
      );
    }

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              gutter,
              size.isAtLeastExpanded ? AppSpacing.xxl : AppSpacing.xl,
              gutter,
              AppSpacing.lg,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: AppSpacing.md),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: size.isAtLeastExpanded
                            ? AppText.display
                            : AppText.headline,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          subtitle!,
                          style: AppText.bodySm,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                if (actions.isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.lg),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final action in actions) ...[
                        action,
                        const SizedBox(width: AppSpacing.sm),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: padBody
                ? Padding(
                    padding: EdgeInsets.symmetric(horizontal: gutter),
                    child: body,
                  )
                : body,
          ),
        ],
      ),
    );
  }
}

/// The Apple version of [AppPage]: a large title that collapses into a compact
/// bar as the page scrolls under it.
///
/// Built by hand rather than with `CupertinoSliverNavigationBar` because the
/// body of every screen here is an arbitrary widget — often a `ListView` the
/// screen owns — not a sliver it can be nested inside. Watching the scroll
/// position and interpolating gets the same behaviour without forcing every
/// screen to be rewritten as slivers.
class _CupertinoPage extends StatefulWidget {
  const _CupertinoPage({
    required this.title,
    required this.body,
    required this.actions,
    required this.gutter,
    required this.padBody,
    this.subtitle,
    this.leading,
  });

  final String title;
  final String? subtitle;
  final Widget body;
  final List<Widget> actions;
  final Widget? leading;
  final double gutter;
  final bool padBody;

  @override
  State<_CupertinoPage> createState() => _CupertinoPageState();
}

class _CupertinoPageState extends State<_CupertinoPage> {
  /// How far the page must scroll for the large title to fully collapse.
  static const _collapseDistance = 52.0;

  double _t = 0;

  bool _onScroll(ScrollNotification notification) {
    // Only the page's own vertical scroll should move the title — not a
    // horizontally scrolling shelf of album art inside it.
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) return false;

    final next = (metrics.pixels / _collapseDistance).clamp(0.0, 1.0);
    if ((next - _t).abs() > 0.01) setState(() => _t = next);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final collapsed = _t > 0.5;

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The compact bar: a centred title that fades in as the big one goes.
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.gutter,
              AppSpacing.sm,
              widget.gutter,
              AppSpacing.sm,
            ),
            child: Row(
              children: [
                if (widget.leading != null) widget.leading!,
                Expanded(
                  child: AnimatedOpacity(
                    opacity: collapsed ? 1 : 0,
                    duration: AppMotion.fast,
                    child: Text(
                      widget.title,
                      style: AppText.titleSm,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (widget.actions.isNotEmpty)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final action in widget.actions) ...[
                        action,
                        const SizedBox(width: AppSpacing.sm),
                      ],
                    ],
                  )
                else if (widget.leading != null)
                  // Keeps the centred title actually centred.
                  const SizedBox(width: 40),
              ],
            ),
          ),
          // The large title, which shrinks and slides away as you scroll.
          ClipRect(
            child: Align(
              alignment: Alignment.topLeft,
              heightFactor: 1 - _t,
              child: Opacity(
                opacity: 1 - _t,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    widget.gutter,
                    AppSpacing.xs,
                    widget.gutter,
                    AppSpacing.lg,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.title,
                        style: AppText.display.copyWith(fontSize: 32),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (widget.subtitle != null) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          widget.subtitle!,
                          style: AppText.bodySm,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: widget.padBody
                  ? Padding(
                      padding:
                          EdgeInsets.symmetric(horizontal: widget.gutter),
                      child: widget.body,
                    )
                  : widget.body,
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom padding that keeps the last list row clear of the mini player and the
/// home indicator.
EdgeInsets listBottomPadding(BuildContext context, {double extra = 0}) =>
    EdgeInsets.only(
      bottom: AppSpacing.xxl + extra + MediaQuery.paddingOf(context).bottom,
    );
