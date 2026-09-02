import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoSliverNavigationBar, NavigationBarBottomMode;
import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../design/design.dart';

/// Standard page frame: a large title, optional actions, and a body that gets
/// responsive horizontal padding.
///
/// Every top-level screen uses it, so headings, gutters and scroll behaviour
/// are identical throughout the app — and so the editorial type scale arrives
/// on every screen without each one choosing a size for itself.
///
/// ## The body is slivers, and that is the whole point of this class
///
/// It used to be an arbitrary box widget, and the iOS branch hand-rolled its
/// own collapsing large title around it: a `NotificationListener` watching
/// scroll offsets, a `setState` per 1% of travel, and an
/// `Align(heightFactor: 1 - t)` squeezing the title out of the layout. The
/// justification written here was that "the body of every screen is an
/// arbitrary widget — often a `ListView` the screen owns — not a sliver it can
/// be nested inside", and rewriting thirty screens was the price of doing it
/// properly.
///
/// That price turned out to be much lower than it looked. Fourteen of the
/// thirty bodies were the same `SettingsList`, which is a `ListView` with
/// exactly one child and became one sliver constructor; four were already a
/// `CustomScrollView` whose slivers just move up a level. What the rewrite
/// buys is everything the imitation could not: the rubber-band stretch, the
/// real title interpolation as it shrinks into the bar, the scroll-edge
/// effect — the bar's background materialising only once content is actually
/// underneath it — the back chevron carrying the previous page's title, and
/// an end to rebuilding the whole page on every scroll frame.
///
/// [AppPage.fill] is the escape hatch for the handful of bodies that are not
/// a list at all: an empty state that centres itself, the desktop settings
/// pane's two-column `Row`. It fills the viewport below the title and does its
/// own scrolling, which is what those want.
///
/// ## What this class may not assume
///
/// **There is no `Scaffold` above it.** Eleven of the thirty call sites render
/// it bare — every `embedded: true` screen returns the page directly so the
/// desktop shell's own chrome can host it, and several settings leaves are
/// only ever shown inside that pane. Reaching for `Scaffold.of` here, or for
/// anything that needs a `Material` ancestor, breaks all of them. See
/// `app_button.dart`, which carries its own `Material` for exactly this
/// reason.
class AppPage extends StatelessWidget {
  const AppPage({
    required this.title,
    required this.slivers,
    this.subtitle,
    this.actions = const [],
    this.leading,
    this.searchField,
    this.padBody = true,
    super.key,
  }) : fill = null;

  /// A page whose body is one widget filling the space under the title rather
  /// than a list scrolling beneath it.
  ///
  /// For content that centres itself ([EmptyState]) or lays out in columns
  /// (the desktop settings pane). The child is given the remaining viewport
  /// and scrolls itself if it needs to; the large title above it does not
  /// collapse, because there is no scroll offset here for it to collapse
  /// against, and a title that shrank in response to a list inside a pane
  /// beside it would be worse than one that held still.
  const AppPage.fill({
    required this.title,
    required Widget body,
    this.subtitle,
    this.actions = const [],
    this.leading,
    this.padBody = true,
    super.key,
  }) : fill = body,
       slivers = const [],
       searchField = null;

  final String title;
  final String? subtitle;

  /// The page's content. Slivers, not boxes — see this class's own doc
  /// comment. Empty on [AppPage.fill].
  final List<Widget> slivers;

  /// [AppPage.fill]'s body, and null otherwise.
  final Widget? fill;

  final List<Widget> actions;
  final Widget? leading;

  /// A search field to sit under the large title, in the navigation bar's own
  /// bottom slot rather than in the page's content.
  ///
  /// This is the iOS 26 arrangement and it is not cosmetic: the field
  /// collapses as the page scrolls and comes back when it is scrolled up
  /// again, so it costs nothing while somebody is reading. Explore's own
  /// field used to sit in a fixed `Column` above the results and therefore
  /// never went away — which is most of why that screen read as a web page
  /// with a search box bolted to the top of it.
  ///
  /// Apple only. Elsewhere the field is rendered as an ordinary first sliver.
  final Widget? searchField;

  /// Set false when the body manages its own horizontal padding (grids that
  /// bleed to the edge, for example).
  final bool padBody;

  @override
  Widget build(BuildContext context) {
    final breakpoint = Layout.of(context);
    final gutter = Layout.gutter(breakpoint);

    // The sliver navigation bar is the phone's frame. A wide window gets the
    // flat header below instead: a large title that collapses is answering a
    // question — "how do I keep the title while reclaiming its height?" — that
    // a 1400pt-tall desktop pane does not ask, and the desktop settings pane
    // nests one of these pages inside another, where two collapsing titles
    // reacting to two different scroll positions is simply noise.
    if (AppPlatform.isCupertino && !breakpoint.isAtLeastExpanded) {
      return _cupertino(context, gutter);
    }
    return _flat(context, breakpoint, gutter);
  }

  Widget _cupertino(BuildContext context, double gutter) {
    final music = context.music;
    final width = MediaQuery.sizeOf(context).width;

    final navigationBar = searchField != null
        ? CupertinoSliverNavigationBar.search(
            searchField: searchField!,
            largeTitle: _largeTitle(width),
            leading: leading,
            trailing: _trailing(),
            backgroundColor: music.canvas,
            stretch: true,
            bottomMode: NavigationBarBottomMode.automatic,
          )
        : CupertinoSliverNavigationBar(
            largeTitle: _largeTitle(width),
            leading: leading,
            trailing: _trailing(),
            backgroundColor: music.canvas,
            stretch: true,
          );

    return CustomScrollView(
      slivers: [
        navigationBar,
        // Under the bar rather than inside `largeTitle`, and not for want of
        // trying: the large title is inserted into the tree twice — once
        // expanded, once in the collapsed bar — so a title-plus-subtitle
        // `Column` handed to it would be redrawn at 16pt inside a 44pt bar.
        if (subtitle != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(gutter, 0, gutter, AppSpace.sm),
              child: Text(
                subtitle!,
                style: AppType.metadata.copyWith(color: music.textSecondary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ..._contentSlivers(gutter),
      ],
    );
  }

  /// The large title, in Swayve's own face rather than the system's.
  ///
  /// This is the line the whole iOS pass is drawn along: the *behaviour* is
  /// Apple's — collapse, interpolation, scroll edge, stretch — and the
  /// *voice* is still the product's. `AppType.displayFor` is 27pt on a small
  /// phone against the system's 34, and heavier; a page that opened with San
  /// Francisco Bold would be a different product wearing this one's colours.
  Widget _largeTitle(double width) => Text(
    title,
    style: AppType.displayFor(width),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );

  Widget? _trailing() {
    if (actions.isEmpty) return null;
    if (actions.length == 1) return actions.single;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final action in actions) ...[
          action,
          const SizedBox(width: AppSpace.xs),
        ],
      ],
    );
  }

  /// The flat header every platform but the phone gets: title, subtitle and
  /// actions in a row above the content. Unchanged in appearance from what
  /// stood here before the sliver rewrite.
  Widget _flat(BuildContext context, Breakpoint breakpoint, double gutter) {
    final width = MediaQuery.sizeOf(context).width;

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
                        // The page title is the one piece of expressive type
                        // on an otherwise utility screen, so it takes the
                        // display ramp rather than a fixed size — 27pt on a
                        // small phone and 52pt on a wide desktop, from the
                        // same token.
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
                          // `AppType.metadata` carries none, so it inherits
                          // the ground's primary ink from `DefaultTextStyle`
                          // — and a subtitle set at the same value as the
                          // title above it is a page header with no
                          // hierarchy in it, on every screen that has one.
                          style: AppType.metadata.copyWith(
                            color: context.music.textSecondary,
                          ),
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
            child: fill != null
                ? _padded(fill!, gutter)
                : CustomScrollView(
                    slivers: [
                      if (searchField != null)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              gutter,
                              0,
                              gutter,
                              AppSpace.sm,
                            ),
                            child: searchField,
                          ),
                        ),
                      ..._contentSlivers(gutter),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  /// The content, with the responsive gutter applied once around the whole
  /// run rather than by each sliver.
  ///
  /// `hasScrollBody: false` on the [AppPage.fill] path is load-bearing:
  /// [EmptyState] is a `Center` inside a `SingleChildScrollView`, and given an
  /// unbounded scroll body it would collapse to its intrinsic height and stop
  /// centring. False gives it the viewport's own height to centre inside, and
  /// still lets it scroll when the text is too tall for a small phone in
  /// landscape.
  List<Widget> _contentSlivers(double gutter) {
    if (fill != null) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _padded(fill!, gutter),
        ),
      ];
    }
    if (!padBody) return slivers;
    return [
      for (final sliver in slivers)
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: sliver,
        ),
    ];
  }

  Widget _padded(Widget child, double gutter) => padBody
      ? Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: child,
        )
      : child;
}

/// Bottom padding that keeps the last list row clear of the chrome below it.
///
/// A caller never has to know what that chrome currently is, and this is the
/// one thing worth understanding about this function. On Android and on iOS
/// below 26, `MobileShell` sets `extendBody: true`, so pages run underneath
/// the player and the tabs; in return the `Scaffold` measures the whole
/// `bottomNavigationBar` block — card, tab bar, home indicator, and whatever
/// the block happens to be this frame — and publishes it into the body's own
/// `MediaQuery` as `padding.bottom`. On iOS 26 the same number arrives from
/// the other direction: there is no `bottomNavigationBar` at all, and
/// `SceneDelegate.updateFlutterSafeArea` publishes the native tab bar and
/// accessory's measured height through `additionalSafeAreaInsets`. The
/// `MediaQuery.paddingOf` below reads whichever it is, every frame, which is
/// why the mini player collapsing to nothing when playback stops takes its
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
