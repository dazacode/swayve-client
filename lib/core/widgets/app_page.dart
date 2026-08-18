import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../design/design.dart';

/// Standard page frame: a large title, optional actions, and a body that gets
/// responsive horizontal padding.
///
/// Every top-level screen uses it, so headings, gutters and scroll behaviour
/// are identical throughout the app — and so the editorial type scale arrives
/// on every screen without each one choosing a size for itself.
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
    final breakpoint = Layout.of(context);
    final gutter = Layout.gutter(breakpoint);
    final width = MediaQuery.sizeOf(context).width;

    // iOS shrinks a large title into the navigation bar as the page scrolls;
    // the title is never simply static at the top. Doing it here means every
    // screen gets the behaviour without knowing about it.
    if (AppPlatform.isCupertino && !breakpoint.isAtLeastExpanded) {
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
              breakpoint.isAtLeastExpanded ? AppSpace.xl : AppSpace.lg,
              gutter,
              AppSpace.md,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (leading != null) ...[
                  leading!,
                  const SizedBox(width: AppSpace.sm),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        // The page title is the one piece of expressive type on
                        // an otherwise utility screen, so it takes the display
                        // ramp rather than a fixed size — 27pt on a small phone
                        // and 52pt on a wide desktop, from the same token.
                        style: breakpoint.isAtLeastExpanded
                            ? AppType.displayFor(width)
                            : AppType.heading,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: AppSpace.xxs),
                        Text(
                          subtitle!,
                          // The quieter voice states its colour. A bare
                          // `AppType.metadata` carries none, so it inherits the
                          // ground's primary ink from `DefaultTextStyle` — and a
                          // subtitle set at the same value as the title above it
                          // is a page header with no hierarchy in it, on every
                          // screen that has one.
                          style: AppType.metadata
                              .copyWith(color: context.music.textSecondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                if (actions.isNotEmpty) ...[
                  const SizedBox(width: AppSpace.md),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final action in actions) ...[
                        action,
                        const SizedBox(width: AppSpace.xs),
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
    final width = MediaQuery.sizeOf(context).width;

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The compact bar: a centred title that fades in as the big one goes.
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.gutter,
              AppSpace.xs,
              widget.gutter,
              AppSpace.xs,
            ),
            child: Row(
              children: [
                if (widget.leading != null) widget.leading!,
                Expanded(
                  child: AnimatedOpacity(
                    opacity: collapsed ? 1 : 0,
                    duration: AppMotion.of(context, AppMotion.fast),
                    child: Text(
                      widget.title,
                      style: AppType.title,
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
                        const SizedBox(width: AppSpace.xs),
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
                    AppSpace.xxs,
                    widget.gutter,
                    AppSpace.md,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.title,
                        style: AppType.displayFor(width),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (widget.subtitle != null) ...[
                        const SizedBox(height: AppSpace.xxs),
                        Text(
                          widget.subtitle!,
                          // Same correction as the platform branch above, and
                          // it has to be made twice because the two branches
                          // draw the header separately.
                          style: AppType.metadata
                              .copyWith(color: context.music.textSecondary),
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

/// Bottom padding that keeps the last list row clear of the chrome below it.
///
/// A caller never has to know what that chrome currently is, and this is the
/// one thing worth understanding about this function. `MobileShell` sets
/// `extendBody: true`, so pages run underneath the player and the tabs; in
/// return the `Scaffold` measures the whole `bottomNavigationBar` block — card,
/// tab bar, home indicator, and whatever the block happens to be this frame —
/// and publishes it into the body's own `MediaQuery` as `padding.bottom`. The
/// `MediaQuery.paddingOf` below reads exactly that, every frame, which is why
/// the mini player collapsing to nothing when playback stops takes its
/// clearance with it and no screen has to be told.
///
/// So [extra] is for a screen's *own* floating furniture and nothing else. It
/// carried `AppSizes.miniPlayerHeight` at eight call sites for a while, which
/// was dead space when the chrome was opaque and is now a double count: the
/// measurement already includes the player. Passing it adds the card twice.
EdgeInsets listBottomPadding(BuildContext context, {double extra = 0}) =>
    EdgeInsets.only(
      bottom: AppSpace.xl + extra + MediaQuery.paddingOf(context).bottom,
    );
