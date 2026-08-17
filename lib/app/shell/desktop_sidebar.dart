import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/models/collections.dart';
import '../../core/services/library_store.dart';
import '../../core/services/sound_controller.dart';
import '../../core/utils/formatting.dart';
import '../../design/design.dart';
import '../router.dart';
import '../theme/platform.dart';
import 'nav_destination.dart';

/// The navigation sidebar.
///
/// Three things carry the design, and all three changed when the interface
/// moved to this composition:
///
/// * **Selection is a filled block.** It used to be an accent bar against the
///   leading edge, on the argument that a filled rounded rectangle is how
///   dashboards mark a selection. That argument loses to the plain fact that
///   every music application in existence marks it this way, and a reader
///   arriving from one of them should not have to work out where they are. The
///   block is the accent — which means it is the *record's* colour, so the
///   selected destination is tinted by whatever is playing.
/// * **The rail is content, not chrome.** Under the destinations sits a run of
///   real albums with real covers, which is what stops a sidebar reading as a
///   settings menu. Everything above it is navigation; everything below it is
///   the library itself.
/// * **Nothing is a panel.** The sidebar sits directly on the canvas with no
///   surface behind it and no rule beside it. The content region is the raised
///   panel, and the sidebar reads as the page margin it is.
///
/// Collapses to icons below the `wide` breakpoint. The breakpoint decides the
/// *width* rather than the sidebar measuring itself, so the chrome and the
/// pages inside it agree about how much room there is. What gets drawn inside
/// that width is a separate question, and that one the sidebar does answer by
/// measuring — see [_DesktopSidebarState._expandFrom].
class DesktopSidebar extends StatefulWidget {
  const DesktopSidebar({
    required this.index,
    required this.collapsed,
    required this.onSelect,
    super.key,
  });

  /// The selected destination, as a flat index across [desktopGroups].
  final int index;

  final bool collapsed;
  final ValueChanged<int> onSelect;

  @override
  State<DesktopSidebar> createState() => _DesktopSidebarState();
}

class _DesktopSidebarState extends State<DesktopSidebar> {
  /// How many albums the rail shows before "Show more".
  ///
  /// Four rather than the eight the rail can hold: the rail is a shortcut, not
  /// a second Albums page, and the fold is what keeps the pinned destinations
  /// at the bottom of the sidebar reachable without scrolling on a laptop.
  static const _railCollapsed = 4;
  static const _railExpanded = 12;

  /// The width at which the rail draws labels rather than glyphs alone.
  ///
  /// Measured from the constraints the rail is actually being given, rather
  /// than read off `widget.collapsed`, and the difference is the whole point.
  /// The flag flips the instant the window crosses the breakpoint, while the
  /// [AnimatedContainer] below takes [AppMotion.standard] to travel between
  /// [AppSizes.sidebarCollapsed] and [AppSizes.sidebarWidth] — so for every
  /// frame of a widening the flag said "expanded" and the rail was still 72
  /// across. The expanded destination row's fixed furniture alone comes to
  /// 57pt (12 + a 21pt glyph + 12 + 12) in the 56pt lane that leaves, and the
  /// Sound engineer row wanted about 45 more once the "New" pill was in it; the
  /// album rail underneath wanted another 8 for a 36pt cover it had no room
  /// for. None of it was visible — the [ClipRect] saw to that — and all of it
  /// was a RenderFlex overflow in the log every time somebody dragged the
  /// window past 1280.
  ///
  /// Measuring is the honest fix: a label is in the tree exactly when the row
  /// it sits in has room to draw it. A [FittedBox] over the row, or making the
  /// furniture flexible, would also stop the complaint, but both keep the label
  /// in the tree and squeeze it through a hundred unreadable widths on the way
  /// past — a shrinking smear of type is a worse frame than a glyph on its own.
  ///
  /// 190 rather than the full [AppSizes.sidebarWidth] because waiting for the
  /// end of the travel would hold every label back until the animation had
  /// finished, and 190 is where the widest row — Sound engineer, carrying the
  /// pill — has its 57pt of furniture, the pill's 45, and enough left over for
  /// the label to be worth drawing at all.
  static const _expandFrom = 190.0;

  bool _railOpen = false;

  @override
  Widget build(BuildContext context) {
    // The sound engineer is new until it has been used once. `isTuned` is set
    // by the listening test the first time somebody finishes it, which is
    // exactly the moment the introduction has been made.
    final tuned = context.select<SoundController, bool>((s) => s.isTuned);

    return AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.standard),
      curve: AppMotion.curve,
      width:
          widget.collapsed ? AppSizes.sidebarCollapsed : AppSizes.sidebarWidth,
      // Clipping is what keeps the frame in which the composition changes from
      // painting a glyph or a hairline outside the rail. It is not what keeps
      // the layout legal — [_expandFrom] does that.
      child: ClipRect(
        child: LayoutBuilder(
          builder: (context, constraints) => _rail(
            collapsed: constraints.maxWidth < _expandFrom,
            tuned: tuned,
          ),
        ),
      ),
    );
  }

  /// The rail's contents at the width it is currently being given.
  ///
  /// Built inside the [LayoutBuilder] rather than in [build] so that
  /// [collapsed] can be the measured answer everywhere it is consulted — the
  /// destinations, the headings and the album rail all have to agree about it,
  /// and the one way to guarantee they do is to hand them all the same value.
  Widget _rail({required bool collapsed, required bool tuned}) {
    final scrolling = <Widget>[];
    final pinned = <Widget>[];
    var flat = 0;

    for (final group in desktopGroups) {
      final target = group.pinned ? pinned : scrolling;

      if (group.header != null && !collapsed) {
        target.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(
              _lane + AppSpace.sm,
              AppSpace.md,
              AppSpace.sm,
              AppSpace.xs,
            ),
            child: UtilityLabel(group.header!),
          ),
        );
      } else if (group.ruled || (group.header != null && collapsed)) {
        target.add(const _Rule());
      } else if (target.isNotEmpty) {
        target.add(const SizedBox(height: AppSpace.md));
      }

      for (final destination in group.destinations) {
        final position = flat++;
        target.add(
          _NavItem(
            destination: destination,
            selected: position == widget.index,
            collapsed: collapsed,
            showTag: !tuned,
            onTap: () => widget.onSelect(position),
          ),
        );
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _lane),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Wordmark(collapsed: collapsed),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  ...scrolling,
                  // The rule that separates the app's own places from the
                  // library itself, and it is drawn at both widths now. It used
                  // to be part of the album rail, which the collapsed sidebar
                  // drops entirely; the collection below it is not something a
                  // narrow window should take away.
                  const _Rule(),
                  _LikedShelf(collapsed: collapsed),
                  if (!collapsed)
                    _AlbumRail(
                      limit: _railOpen ? _railExpanded : _railCollapsed,
                      open: _railOpen,
                      onToggle: () => setState(() => _railOpen = !_railOpen),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          ...pinned,
          const SizedBox(height: AppSpace.sm),
        ],
      ),
    );
  }
}

/// The sidebar's own margin, and therefore the left edge every row in it
/// shares. The rows carry their own padding inside this.
const double _lane = AppSpace.xs;

/// Sidebar glyphs. A step above the theme's 20 because they carry the
/// destination on their own once the sidebar collapses.
const double _navIconSize = 21;

/// One row of the sidebar. Deliberately below [AppSizes.minTouchTarget]: this
/// is a pointer-driven rail on a desktop, and 44 across seven rows plus a
/// heading is more sidebar than a 13" laptop has.
const double _rowHeight = 40;

/// `Tooltip`, except its hover popup is skipped on real Windows.
///
/// That popup is what corrupts the Windows accessibility tree until the process
/// crashes — see [AppPlatform.isWindowsDevice]. Narrator still gets the words,
/// carried on the semantics node's own tooltip property.
Widget _windowsSafeTooltip({required String message, required Widget child}) {
  if (AppPlatform.isWindowsDevice) {
    return Semantics(tooltip: message, child: child);
  }
  return Tooltip(message: message, child: child);
}

/// The hairline that separates one run of destinations from the next.
class _Rule extends StatelessWidget {
  const _Rule();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.sm,
      ),
      child: Divider(height: 1, thickness: 1, color: context.music.divider),
    );
  }
}

/// The wordmark.
///
/// Typographic, with no box around it. A coloured tile with a glyph in it is
/// what every dashboard template puts in this corner; the name set in the
/// product's own face is the thing that reads as a masthead.
///
/// This used to be "M/S", and it used to hold that same mark at both rail
/// widths — smaller when collapsed, never shortened. The argument then was that
/// the rail changes width whenever the window crosses 1280, which on a laptop
/// with a second monitor is several times a day, and a mark that becomes a
/// *different* mark each time is two logos rather than one.
///
/// Six glyphs took that option away. "SWAYVE" at the collapsed size does not fit
/// the 48pt lane a 72pt rail leaves once its margin and the row padding are off,
/// and a `Text` that does not fit wraps — which is how the old mark once
/// rendered as "M/" over "S", reading as a bug rather than as a mark.
///
/// So it shortens now, and the thing it shortens to is not arbitrary: it is the
/// letter the app icon itself falls back on, where the S carries the mark and
/// the wave disappears at 29pt. A wordmark and its monogram are one identity at
/// two sizes, which is the same thing the old comment was reaching for when it
/// said a lockup keeps its shape at a small size. See `docs/BRAND.md`.
class _Wordmark extends StatelessWidget {
  const _Wordmark({required this.collapsed});

  final bool collapsed;

  /// Sized against the 48pt lane the collapsed rail leaves, with enough slack
  /// left over that a large text scale still lands inside it.
  static const _collapsedSize = 16.0;

  @override
  Widget build(BuildContext context) {
    final mark = Text(
      // The wordmark expanded, and the icon's own letter once the rail has
      // collapsed to glyphs — which is the same compression the app icon makes,
      // where the S carries the mark and the wave falls away at 29pt.
      collapsed ? 'S' : 'SWAYVE',
      style: AppType.section.copyWith(
        fontSize: collapsed ? _collapsedSize : 22,
        fontWeight: FontWeight.w900,
        // Tracking is a proportion of the size, so the tighter setting comes off
        // with it. Six caps of Geist Black want the wordmark closed right up;
        // a lone S has no neighbour to close against and gives most of it back.
        letterSpacing: collapsed ? -0.4 : -1.1,
      ),
      textAlign: collapsed ? TextAlign.center : TextAlign.start,
      // Belt and braces over the sizing above. A text scale far enough past 1
      // can outgrow even the smaller setting, and one line trimmed at the rail's
      // edge is still recognisably a wordmark where two lines are not.
      maxLines: 1,
      softWrap: false,
    );

    return _windowsSafeTooltip(
      message: 'Swayve',
      child: Semantics(
        header: true,
        label: 'Swayve',
        excludeSemantics: true,
        child: Padding(
          // Expanded, the horizontal padding is the same 12 every destination
          // row carries, so the mark's left edge lines up with their labels.
          // Collapsed, there is nothing left to line up with — the glyphs below
          // are centred in the rail — so the padding gives the lane back to the
          // mark instead of spending it on an alignment nobody can see.
          padding: EdgeInsets.fromLTRB(
            collapsed ? AppSpace.xxs : AppSpace.sm,
            AppSpace.lg,
            collapsed ? AppSpace.xxs : AppSpace.sm,
            AppSpace.lg,
          ),
          child: collapsed ? Center(child: mark) : mark,
        ),
      ),
    );
  }
}

/// One destination.
///
/// Selected is a filled block in the accent with the glyph and the label in
/// [MusicTheme.onAccent] — computed rather than assumed white, because the
/// accent is the record's colour and half the records in a library produce a
/// block that black type belongs on. Hovered is a neutral wash and nothing
/// else.
class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.destination,
    required this.selected,
    required this.collapsed,
    required this.showTag,
    required this.onTap,
  });

  final NavDestination destination;
  final bool selected;
  final bool collapsed;

  /// False once the destination has been used, which is what retires the
  /// "New" pill instead of leaving it on for ever.
  final bool showTag;

  final VoidCallback onTap;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final selected = widget.selected;
    final destination = widget.destination;

    final foreground = selected
        ? music.onAccentField
        : _hovered
            ? music.textPrimary
            : music.textSecondary;

    final icon = Icon(
      selected ? destination.selectedIcon : destination.icon,
      size: _navIconSize,
      color: foreground,
    );

    final tag = destination.tag;

    final Widget content = widget.collapsed
        ? Center(child: icon)
        : Row(
            children: [
              const SizedBox(width: AppSpace.sm),
              icon,
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text(
                  destination.label,
                  style: AppType.body.copyWith(
                    color: foreground,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (tag != null && widget.showTag) ...[
                const SizedBox(width: AppSpace.xs),
                _Tag(tag, onAccent: selected),
              ],
              const SizedBox(width: AppSpace.sm),
            ],
          );

    Widget row = Semantics(
      button: true,
      selected: selected,
      label: destination.label,
      // The node carries the tap itself. Excluding the children keeps the
      // sidebar reading as a list of destinations rather than as a list of
      // icons and a list of labels, but it also drops the gesture detector's
      // own action — so without this, Narrator could read the row and not press
      // it.
      onTap: widget.onTap,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 1),
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.fast),
              curve: AppMotion.curve,
              height: _rowHeight,
              decoration: BoxDecoration(
                color: selected
                    ? music.accentField
                    : _hovered
                        ? music.surfaceRaised
                        : const Color(0x00000000),
                borderRadius: AppRadii.allSmall,
              ),
              child: content,
            ),
          ),
        ),
      ),
    );

    if (widget.collapsed) {
      row = _windowsSafeTooltip(message: destination.label, child: row);
    }
    return row;
  }
}

/// The "New" pill.
class _Tag extends StatelessWidget {
  const _Tag(this.text, {required this.onAccent});

  final String text;

  /// True when the pill is sitting on the selected block, where the accent it
  /// would otherwise be filled with is the background behind it.
  final bool onAccent;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.xs,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: onAccent ? music.onAccentField : music.accentField,
        borderRadius: AppRadii.allPill,
      ),
      child: Text(
        text,
        style: AppType.caption.copyWith(
          color: onAccent ? music.accentField : music.onAccentField,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Liked songs, at the head of the sidebar's content half.
///
/// Three places were possible and two of them are wrong. *Inside* the Recent
/// rail is wrong because that rail is a run of records — real covers, real
/// artists, real counts — and this is not an album; dropping it in among them
/// would make the fourth item in a list of albums be a thing that is not one.
/// *Among the destinations* is wrong because those are the application's own
/// places, the same eight on every machine, and this is a collection somebody
/// made: a sidebar that mixes "where you can go" with "what you have kept"
/// stops being navigable by shape.
///
/// So it opens the content half instead, directly under the rule that already
/// separates navigation from library and directly above "Recent". Everything
/// below that rule is the library; the first thing in the library is the part
/// of it that is yours.
///
/// It survives the collapse to icons, which the album rail does not. The rail
/// is a shortcut to things that are one click away anyway through Albums; this
/// is the only route to the collection in the whole desktop chrome, and a route
/// that disappears when the window is dragged narrow is not a route.
class _LikedShelf extends StatefulWidget {
  const _LikedShelf({required this.collapsed});

  final bool collapsed;

  @override
  State<_LikedShelf> createState() => _LikedShelfState();
}

class _LikedShelfState extends State<_LikedShelf> {
  bool _hovered = false;

  /// The same square the rail's covers take, so the two line up down the left
  /// edge of the sidebar even though one holds a record and the other a glyph.
  static const _tile = 36.0;

  @override
  Widget build(BuildContext context) {
    // The count alone. Selecting the list would rebuild this row every time a
    // like was made anywhere in the app, to redraw a number that had not
    // changed in most of those cases.
    final count = context.select<LibraryStore, int>((s) => s.likedCount);
    final music = context.music;

    void open() => AppNavigator.openLikedSongs(context);

    // Ink, not the accent and not red. The accent is the playing record's own
    // colour and means "this is the live thing"; a heart that wore it would
    // change hue with the music and read as playback. Red is [MusicTheme]'s
    // negative, which means something failed.
    final mark = Container(
      width: _tile,
      height: _tile,
      decoration: BoxDecoration(
        color: music.surfaceRaised,
        borderRadius: ArtworkShape.collection.radius(_tile),
      ),
      child: Icon(
        Icons.favorite_rounded,
        size: 18,
        color: music.textPrimary,
      ),
    );

    final Widget content = widget.collapsed
        ? Center(
            child: Icon(
              Icons.favorite_rounded,
              size: _navIconSize,
              color: _hovered ? music.textPrimary : music.textSecondary,
            ),
          )
        : Row(
            children: [
              mark,
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Liked songs',
                      style: AppType.body.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      count == 0
                          ? 'Nothing yet'
                          : '$count ${count == 1 ? 'song' : 'songs'}',
                      style: AppType.caption.copyWith(color: music.textDisabled),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          );

    Widget row = Semantics(
      button: true,
      label: 'Liked songs',
      // The node carries the tap itself, for the reason spelled out on
      // [_NavItem]: excluding the children is what makes this read as one
      // collection, and it drops the gesture detector's own action with them.
      onTap: open,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: open,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.instant),
            // Collapsed, it is a destination-shaped row and takes a
            // destination's height, so the glyphs above it and this one sit on
            // the same rhythm.
            height: widget.collapsed ? _rowHeight : null,
            padding: widget.collapsed
                ? EdgeInsets.zero
                : const EdgeInsets.all(AppSpace.xs),
            decoration: BoxDecoration(
              color: _hovered ? music.surfaceRaised : const Color(0x00000000),
              borderRadius: AppRadii.allSmall,
            ),
            child: content,
          ),
        ),
      ),
    );

    if (widget.collapsed) {
      row = _windowsSafeTooltip(message: 'Liked songs', child: row);
    }
    return row;
  }
}

/// The albums that arrived most recently, under the destinations.
///
/// This is the sidebar's content half: real covers, real names, real counts.
/// Recently *added* rather than recently played, because the rail's job is to
/// put the thing you have not listened to yet one click away — what you have
/// been playing is already on Home, at the top of the page.
class _AlbumRail extends StatelessWidget {
  const _AlbumRail({
    required this.limit,
    required this.open,
    required this.onToggle,
  });

  final int limit;
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    // Only the rail's own slice is selected, so a play — which notifies the
    // store — does not rebuild the sidebar.
    final albums = context.select<LibraryStore, List<Album>>(
      (library) => library.recentlyAddedAlbums,
    );

    if (albums.isEmpty) return const SizedBox.shrink();

    final shown = albums.take(limit).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(
            AppSpace.sm,
            AppSpace.xs,
            AppSpace.sm,
            AppSpace.xs,
          ),
          child: UtilityLabel('Recent'),
        ),
        for (final album in shown) _RailItem(album: album),
        if (albums.length > limit || open)
          _ShowMore(open: open, onTap: onToggle),
      ],
    );
  }
}

/// One album in the rail.
class _RailItem extends StatefulWidget {
  const _RailItem({required this.album});

  final Album album;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _hovered = false;

  static const _artwork = 36.0;

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final count = album.tracks.length;
    final music = context.music;

    void open() => AppNavigator.openAlbum(context, album);

    return Semantics(
      button: true,
      label: joinParts([album.displayName, album.artist], separator: ', '),
      // The node carries the tap itself, for the reason spelled out on
      // [_NavItem]: excluding the children is what makes the row read as one
      // album rather than as a cover, a title and a count, but it also drops
      // the gesture detector's own action — and a node flagged as a button with
      // a label and no action is one Narrator can read out and cannot press.
      onTap: open,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: open,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.instant),
            padding: const EdgeInsets.all(AppSpace.xs),
            decoration: BoxDecoration(
              color:
                  _hovered ? music.surfaceRaised : const Color(0x00000000),
              borderRadius: AppRadii.allSmall,
            ),
            child: Row(
              children: [
                MusicArtwork(
                  size: _artwork,
                  shape: ArtworkShape.album,
                  path: album.artworkPath,
                  label: album.displayName,
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        album.displayName,
                        style: AppType.body.copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '$count ${count == 1 ? 'song' : 'songs'}',
                        // The count is the quietest thing in the rail — the
                        // cover and the album's name are what a reader is
                        // scanning for — so it takes the disabled step rather
                        // than inheriting the primary ink the row's title sits
                        // in.
                        style:
                            AppType.caption.copyWith(color: music.textDisabled),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The fold at the bottom of the rail.
class _ShowMore extends StatefulWidget {
  const _ShowMore({required this.open, required this.onTap});

  final bool open;
  final VoidCallback onTap;

  @override
  State<_ShowMore> createState() => _ShowMoreState();
}

class _ShowMoreState extends State<_ShowMore> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final color = _hovered ? music.textPrimary : music.textSecondary;

    return Semantics(
      button: true,
      expanded: widget.open,
      label: widget.open ? 'Show less' : 'Show more',
      // The node carries the tap itself — again for the reason on [_NavItem].
      // This is the only control that opens the rest of the rail, so without an
      // action of its own the second half of the album list is reachable with a
      // mouse and by no other means.
      onTap: widget.onTap,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpace.sm,
              AppSpace.sm,
              AppSpace.sm,
              AppSpace.md,
            ),
            child: Row(
              children: [
                // Flexible rather than fixed: this row only ever draws at the
                // expanded width, where the words fit several times over, but
                // they are the one thing here that grows with the text scale
                // and the lane is not. Yielding is cheaper than overflowing.
                Flexible(
                  child: Text(
                    widget.open ? 'Show less' : 'Show more',
                    style: AppType.body.copyWith(fontSize: 14, color: color),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: AppSpace.xxs),
                AnimatedRotation(
                  turns: widget.open ? 0.5 : 0,
                  duration: AppMotion.of(context, AppMotion.fast),
                  curve: AppMotion.curve,
                  child: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: color,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
