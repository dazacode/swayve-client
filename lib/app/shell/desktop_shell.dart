import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/services/library_store.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../../features/albums/albums_screen.dart';
import '../../features/artists/artists_screen.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/songs_screen.dart';
import '../../features/player/desktop_player_bar.dart';
import '../../features/search/search_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/sync/desktop_sync_screen.dart';
import '../theme/platform.dart';
import 'nav_destination.dart';

/// Desktop layout: a sidebar down the left, a content region that is the only
/// thing that changes, and the transport strip along the bottom of everything.
///
/// Three rules hold the shell together:
///
/// * **The chrome never moves.** Opening an album, an artist or the sound
///   settings routes *inside* the content region, so the sidebar and the player
///   stay exactly where they were. That's why each destination owns a
///   [Navigator] of its own rather than pushing onto the root one, which would
///   cover the whole window.
/// * **Every destination stays alive.** The pages sit in an [IndexedStack], so
///   scroll positions and half-finished states survive a trip to Settings and
///   back.
/// * **The sidebar is not a control panel.** It is drawn here rather than taken
///   from a widget library, because every navigation component on offer marks
///   its selection with a filled rounded rectangle — which is how dashboards
///   look, and this is a music application. Selection is an accent bar on the
///   leading edge, a tinted icon and brighter type; nothing is boxed.
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  /// In the order [desktopGroups] presents them, which is the contract between
  /// the sidebar and this list.
  static const _pages = <Widget>[
    HomeScreen(),
    SearchScreen(),
    SongsScreen(),
    AlbumsScreen(),
    ArtistsScreen(),
    DesktopSyncScreen(),
    SettingsScreen(embedded: true),
  ];

  static const _searchIndex = 1;
  static const _settingsIndex = 6;

  /// Ctrl+1 … Ctrl+7, in destination order. Listed rather than computed because
  /// [LogicalKeyboardKey] has no "the nth digit" accessor.
  static const _digitKeys = <LogicalKeyboardKey>[
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
  ];

  late final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    for (var i = 0; i < _pages.length; i++) GlobalKey<NavigatorState>(),
  ];

  /// Every shortcut carries a modifier, deliberately.
  ///
  /// A bare key here would be swallowed before the search field, the metadata
  /// editors or the folder picker ever saw it — Space would stop typing a space
  /// and start pausing the music. Anything reachable from the sidebar is worth
  /// a Ctrl combination and nothing more.
  late final Map<ShortcutActivator, Intent> _shortcuts = {
    const SingleActivator(LogicalKeyboardKey.keyK, control: true):
        const _OpenSearchIntent(),
    // Where a preferences window lives on every desktop in the world.
    const SingleActivator(LogicalKeyboardKey.comma, control: true):
        const _SelectDestinationIntent(_settingsIndex),
    for (var i = 0; i < _pages.length && i < _digitKeys.length; i++)
      SingleActivator(_digitKeys[i], control: true): _SelectDestinationIntent(i),
  };

  int _index = 0;

  void _select(int index) {
    if (index < 0 || index >= _pages.length) return;
    if (index == _index) {
      // Selecting the destination you are already on returns it to its root,
      // which is what a second click on a sidebar entry means everywhere else.
      _navigatorKeys[index].currentState?.popUntil((route) => route.isFirst);
      return;
    }
    setState(() => _index = index);
  }

  @override
  Widget build(BuildContext context) {
    // Nothing in this method reads the controller.
    //
    // It used to select the device name here, and watching the controller
    // wholesale before that rebuilt this method — and with it every page
    // navigator inside the IndexedStack — on each tick of a scan. Rebuilding
    // that many navigators reparents the semantics tree, which is precisely
    // what the Windows accessibility bridge cannot reconcile, so a scan buried
    // the log in AXTree failures and the window stopped painting updates until
    // a navigation forced a fresh frame. Live status now belongs to the one
    // small widget that shows it, and scan progress cannot reach the pages at
    // all.
    final breakpoint = Layout.of(context);
    final collapsed = !breakpoint.isAtLeastWide;

    return Shortcuts(
      shortcuts: _shortcuts,
      child: Actions(
        actions: <Type, Action<Intent>>{
          _OpenSearchIntent: CallbackAction<_OpenSearchIntent>(
            onInvoke: (_) {
              _select(_searchIndex);
              return null;
            },
          ),
          _SelectDestinationIntent:
              CallbackAction<_SelectDestinationIntent>(
            onInvoke: (intent) {
              _select(intent.index);
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: AppColors.canvas,
            body: Column(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      _Sidebar(
                        index: _index,
                        collapsed: collapsed,
                        onSelect: _select,
                      ),
                      Expanded(
                        child: _Content(
                          index: _index,
                          maxWidth: Layout.maxContentWidth(breakpoint),
                          navigatorKeys: _navigatorKeys,
                          pages: _pages,
                        ),
                      ),
                    ],
                  ),
                ),
                // Full width, under both the sidebar and the content: the
                // transport is the one thing that belongs to the whole window
                // rather than to whatever page is showing.
                const DesktopPlayerBar(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The pages, and the only region of the window that navigation changes.
class _Content extends StatelessWidget {
  const _Content({
    required this.index,
    required this.maxWidth,
    required this.navigatorKeys,
    required this.pages,
  });

  final int index;

  /// Where the content stops growing. On a 3440px display a track table run
  /// full width puts the title a foot away from the duration; past this the
  /// canvas keeps going and the content does not.
  final double maxWidth;

  final List<GlobalKey<NavigatorState>> navigatorKeys;
  final List<Widget> pages;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: SizedBox.expand(
          child: IndexedStack(
            index: index,
            children: [
              for (var i = 0; i < pages.length; i++)
                // Keeping every destination alive is what preserves its scroll
                // position — but alive must not mean *running*. Without this, a
                // spinner on a page nobody is looking at keeps ticking, and
                // every one of those frames rebuilds a subtree that is never
                // painted.
                //
                // Gating semantics here as well was tried and made things
                // measurably worse: toggling `ExcludeSemantics` as the
                // selection moves is itself a structural change the Windows
                // accessibility bridge cannot reconcile, and it turned a handful
                // of complaints per session into dozens. `IndexedStack` already
                // keeps hidden children out of the semantics walk.
                TickerMode(
                  enabled: i == index,
                  child: Navigator(
                    key: navigatorKeys[i],
                    onGenerateRoute: (settings) => PageRouteBuilder(
                      settings: settings,
                      transitionDuration: Duration.zero,
                      reverseTransitionDuration: Duration.zero,
                      pageBuilder: (_, _, _) => pages[i],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Raised by Ctrl+K, so the shortcut printed on the search row is real.
class _OpenSearchIntent extends Intent {
  const _OpenSearchIntent();
}

/// Raised by Ctrl+1 … Ctrl+7 and Ctrl+comma.
class _SelectDestinationIntent extends Intent {
  const _SelectDestinationIntent(this.index);

  final int index;
}

/// How far in the icons sit, and therefore the width of the lane the selection
/// indicator lives in. Shared by the brand mark so the sidebar has one left
/// edge rather than three.
const double _iconLane = AppSpace.md;

/// The selection mark: a short accent bar against the leading edge.
///
/// Three points wide because two disappears on a 100% scale display and four
/// starts reading as a block of colour rather than a mark. It is deliberately
/// shorter than the row so it points at the row rather than dividing it.
const double _indicatorWidth = 3;
const double _indicatorHeight = 18;

/// Sidebar glyphs. A step above the theme's 20 because they carry the
/// destination on their own once the sidebar collapses.
const double _navIconSize = 21;

/// The brand mark. One line of the wordmark tall.
const double _markSize = 28;

/// `Tooltip`, except its hover popup is skipped on real Windows.
///
/// That popup is what corrupts the Windows accessibility tree until the
/// process crashes — see [AppPlatform.isWindowsDevice]. Narrator still gets
/// the words, carried on the semantics node's own tooltip property.
Widget _windowsSafeTooltip({required String message, required Widget child}) {
  if (AppPlatform.isWindowsDevice) {
    return Semantics(tooltip: message, child: child);
  }
  return Tooltip(message: message, child: child);
}

/// The navigation sidebar.
///
/// Collapses to icons below the `wide` breakpoint. The breakpoint decides it
/// rather than the sidebar measuring itself, so the chrome and the pages inside
/// it agree about how much room there is.
class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.index,
    required this.collapsed,
    required this.onSelect,
  });

  final int index;
  final bool collapsed;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    // The everyday destinations scroll if the window is short; the pinned ones
    // and the device status stay against the bottom edge.
    final scrolling = <Widget>[];
    final pinned = <Widget>[];
    var flat = 0;

    for (final group in desktopGroups) {
      final target = group.pinned ? pinned : scrolling;

      if (group.header != null) {
        target.add(
          collapsed
              // No room for the words, so the group boundary is drawn as the
              // hairline it would otherwise be implied by.
              ? const _GroupRule()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(
                    _iconLane,
                    AppSpace.lg,
                    AppSpace.md,
                    AppSpace.xs,
                  ),
                  child: UtilityLabel(group.header!),
                ),
        );
      } else if (target.isNotEmpty) {
        target.add(const SizedBox(height: AppSpace.lg));
      }

      for (final destination in group.destinations) {
        final position = flat++;
        target.add(
          _SidebarItem(
            destination: destination,
            selected: position == index,
            collapsed: collapsed,
            onTap: () => onSelect(position),
          ),
        );
      }
    }

    return AnimatedContainer(
      duration: AppMotion.of(context, AppMotion.standard),
      curve: AppMotion.curve,
      width: collapsed ? AppSizes.sidebarCollapsed : AppSizes.sidebarWidth,
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border: Border(right: BorderSide(color: AppColors.divider)),
      ),
      // The labels are dropped the instant the breakpoint changes, while the
      // width is still travelling. Clipping is what keeps that from painting a
      // frame of text outside the panel.
      child: ClipRect(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Brand(collapsed: collapsed),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: scrolling,
                ),
              ),
            ),
            const SizedBox(height: AppSpace.md),
            ...pinned,
            _LibraryStats(collapsed: collapsed),
            _DeviceStatus(collapsed: collapsed),
          ],
        ),
      ),
    );
  }
}

/// The rule that stands in for a group heading once the sidebar has no room for
/// words.
class _GroupRule extends StatelessWidget {
  const _GroupRule();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(
        horizontal: AppSpace.lg,
        vertical: AppSpace.sm,
      ),
      child: Divider(height: 1, thickness: 1, color: AppColors.divider),
    );
  }
}

/// The wordmark.
class _Brand extends StatelessWidget {
  const _Brand({required this.collapsed});

  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    // Flat accent, not a gradient: the design separates with surface value and
    // type, and a two-stop gradient in the corner of the window is the single
    // most reliable way to make an application look like a template.
    const mark = SizedBox(
      width: _markSize,
      height: _markSize,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.accent,
          borderRadius: AppRadii.allSmall,
        ),
        child: Icon(
          Icons.graphic_eq_rounded,
          color: AppColors.textOnAccent,
          size: 16,
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        _iconLane,
        AppSpace.lg,
        AppSpace.md,
        AppSpace.lg,
      ),
      child: collapsed
          ? _windowsSafeTooltip(
              message: 'Music Sync',
              child: const Center(child: mark),
            )
          : Row(
              children: [
                mark,
                const SizedBox(width: AppSpace.sm),
                const Expanded(
                  child: Text(
                    'Music Sync',
                    style: AppType.section,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
    );
  }
}

/// One destination.
///
/// No filled background, no rounded rectangle, no swapped glyph. Selected means
/// brighter type, a Signal Blue icon and the indicator bar; hovered means a
/// wash and nothing else.
class _SidebarItem extends StatefulWidget {
  const _SidebarItem({
    required this.destination,
    required this.selected,
    required this.collapsed,
    required this.onTap,
  });

  final NavDestination destination;
  final bool selected;
  final bool collapsed;
  final VoidCallback onTap;

  @override
  State<_SidebarItem> createState() => _SidebarItemState();
}

class _SidebarItemState extends State<_SidebarItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final selected = widget.selected;
    final iconColor = selected ? AppColors.accent : AppColors.textSecondary;
    final labelColor = selected ? AppColors.textPrimary : AppColors.textSecondary;

    final icon = Icon(
      widget.destination.icon,
      size: _navIconSize,
      color: iconColor,
    );

    final Widget content = widget.collapsed
        ? Center(child: icon)
        : Row(
            children: [
              const SizedBox(width: _iconLane),
              icon,
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Text(
                  widget.destination.label,
                  style: AppType.body.copyWith(
                    color: labelColor,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: AppSpace.md),
            ],
          );

    Widget row = Semantics(
      button: true,
      selected: selected,
      label: widget.destination.label,
      // The node carries the tap itself. Excluding the children keeps the
      // sidebar reading as seven destinations rather than seven icons and seven
      // labels, but it also drops the gesture detector's own action — so
      // without this, Narrator could read the row and not press it.
      onTap: widget.onTap,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.instant),
            curve: AppMotion.curve,
            height: AppSizes.minTouchTarget,
            color: _hovered
                ? context.music.rowHover
                : const Color(0x00000000),
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                AnimatedContainer(
                  duration: AppMotion.of(context, AppMotion.fast),
                  curve: AppMotion.curve,
                  width: _indicatorWidth,
                  height: selected ? _indicatorHeight : 0,
                  decoration: const BoxDecoration(
                    color: AppColors.accent,
                    borderRadius: AppRadii.allPill,
                  ),
                ),
                Positioned.fill(child: content),
              ],
            ),
          ),
        ),
      ),
    );

    if (widget.collapsed) {
      row = _windowsSafeTooltip(
        message: widget.destination.label,
        child: row,
      );
    }
    return row;
  }
}

/// The library's shape, at a glance: how many songs, and how those songs
/// break down into albums and artists.
///
/// Desktop is the source, not a synced copy of one (see the README's role
/// table), so there is no honest "N on device" fraction to print the way the
/// phone has one — the whole library is always local by definition. This
/// stops at the counts themselves and leaves *is it current* to
/// [_DeviceStatus] directly below, which already says so.
class _LibraryStats extends StatelessWidget {
  const _LibraryStats({required this.collapsed});

  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    // Only the three counts are read, and only they trigger a rebuild — the
    // track list itself changes far more often than its shape does, and nothing
    // here needs to know about an individual track.
    final (tracks, albums, artists) =
        context.select<LibraryStore, (int, int, int)>(
      (library) =>
          (library.trackCount, library.albums.length, library.artists.length),
    );

    // No room for a number this size once the rail narrows to icons; the
    // collapsed status dot below is the one bit that still fits at that width.
    if (collapsed) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        _iconLane,
        AppSpace.lg,
        AppSpace.md,
        AppSpace.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text('$tracks', style: AppType.heading),
              const SizedBox(width: AppSpace.xs),
              // Optical, not systematic: see SectionHeader's identical
              // correction for why the small label needs a nudge to sit on the
              // heading's baseline rather than its own.
              const Padding(
                padding: EdgeInsets.only(bottom: 1),
                child: UtilityLabel('Songs'),
              ),
            ],
          ),
          const SizedBox(height: AppSpace.xxs),
          Text(
            '$albums ALBUMS  ·  $artists ARTISTS',
            style: AppType.utility,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// What the computer is doing, in the words somebody who has never heard of a
/// port would use.
///
/// The address and the port it used to print are technical detail, and
/// technical detail is opt-in: Settings states both in full, and this says what
/// they *mean*.
class _DeviceStatus extends StatelessWidget {
  const _DeviceStatus({required this.collapsed});

  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    // Records compare by value, so this rebuilds when the sharing or scanning
    // state changes and — crucially — nothing above it does. Scan progress is
    // already throttled to ten updates a second by the controller, which is the
    // rate this line can express anyway.
    final (name, sharing, scanning, processed, total) =
        context.select<DesktopController, (String, bool, bool, int, int)>(
      (desktop) => (
        desktop.identity.name,
        desktop.isServerRunning,
        desktop.isScanning,
        desktop.scanProgress?.processed ?? 0,
        desktop.scanProgress?.total ?? 0,
      ),
    );

    final (label, tone) = switch ((sharing, scanning)) {
      (_, true) => (
          total > 0 ? 'Adding music  ·  $processed of $total' : 'Adding music',
          StatusTone.active,
        ),
      (true, false) => ('Library up to date', StatusTone.positive),
      (false, false) => ('Not sharing', StatusTone.caution),
    };

    // The device name is what phones see when they pair. It doesn't earn a
    // permanent line in the chrome, but it is worth a hover — and Settings
    // states it in full.
    final message = '$label · shared as "$name"';

    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: _windowsSafeTooltip(
          message: message,
          child: Semantics(
            label: message,
            child: Center(child: _StatusDot(tone: tone)),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        _iconLane,
        AppSpace.md,
        AppSpace.md,
        AppSpace.lg,
      ),
      child: _windowsSafeTooltip(
        message: 'Shared as "$name"',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            UtilityLabel('Your PC', trailing: sharing ? 'Connected' : 'Offline'),
            const SizedBox(height: AppSpace.xs),
            StatusLabel(label, tone: tone),
          ],
        ),
      ),
    );
  }
}

/// The collapsed sidebar's status, reduced to its dot.
///
/// Never colour alone: the word travels with it on the semantics node and in
/// the tooltip, which is the whole of what the expanded sidebar shows.
class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.tone});

  final StatusTone tone;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final color = switch (tone) {
      StatusTone.positive => music.onDevice,
      StatusTone.active => music.syncing,
      StatusTone.caution => AppColors.caution,
      StatusTone.negative => AppColors.negative,
      StatusTone.neutral => AppColors.textSecondary,
    };

    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    );
  }
}
