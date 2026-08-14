import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../design/design.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/library_screen.dart';
import '../../features/player/mini_player.dart';
import '../../features/search/search_screen.dart';
import '../../mobile/mobile_controller.dart';
import '../router.dart';
import 'nav_destination.dart';

/// Phone layout: three tabs, a mini player above the tab bar, and sync tucked
/// away behind the home screen's status chip.
///
/// The rule that shapes it — the same one the desktop shell follows — is that
/// **the chrome never moves**. Opening an album, an artist or settings routes
/// *inside* the current tab, so the player and the tabs stay where they are.
/// That is what each tab owning its own [Navigator] buys: pushing onto the root
/// navigator instead would cover the whole screen and take the player with it,
/// which is exactly what a music app must not do. You should be able to walk
/// the whole library with a song playing and never lose sight of it.
///
/// Only the deliberately modal screens — Now Playing, pairing — go to the root
/// navigator, because covering everything is the point of those.
class MobileShell extends StatefulWidget {
  const MobileShell({super.key});

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> with WidgetsBindingObserver {
  int _index = 0;

  static const _pages = <Widget>[
    HomeScreen(),
    LibraryScreen(),
    SearchScreen(),
  ];

  late final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    for (var i = 0; i < _pages.length; i++) GlobalKey<NavigatorState>(),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Lets Now Playing — which is presented over this whole shell — send
    // someone to an album inside it.
    ShellNavigation.register(() => _navigatorKeys[_index].currentState);
    // And lets a screen inside one tab send somebody to another, which is the
    // only honest way to say "go to your library" from the sync screen.
    ShellNavigation.registerTabs(_goToTab);
  }

  /// Shows a tab, from outside the tab bar.
  ///
  /// The tab is returned to its root on the way, because arriving somewhere by
  /// being sent should look the same as arriving there by tapping — and the tab
  /// may well be several screens deep from something done half an hour ago.
  void _goToTab(int index) {
    if (index < 0 || index >= _pages.length || !mounted) return;
    _navigatorKeys[index].currentState?.popUntil((route) => route.isFirst);
    if (index != _index) setState(() => _index = index);
  }

  @override
  void dispose() {
    ShellNavigation.register(null);
    ShellNavigation.registerTabs(null);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _select(int next) {
    if (next == _index) {
      // Tapping the tab you are already on returns it to its root. Standard
      // behaviour everywhere, and the only way back out of a deep stack
      // without walking every screen in reverse.
      _navigatorKeys[next].currentState?.popUntil((route) => route.isFirst);
      return;
    }
    setState(() => _index = next);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // "Open the app and new music is there" — re-check the computer whenever
    // the app comes back to the foreground.
    if (state != AppLifecycleState.resumed) return;
    final mobile = context.read<MobileController>();
    if (!mobile.isPaired || mobile.isBusy) return;
    mobile.refresh(autoDownload: mobile.autoSync);
  }

  @override
  Widget build(BuildContext context) {
    // No `extendBody`, and no inset threaded into the body's MediaQuery.
    //
    // Both existed to serve a translucent bar: the pages ran full height
    // underneath it and had to be told how much of themselves was behind glass.
    // The chrome is opaque now, so the Scaffold takes the room out of the body
    // for us and adding it back would only leave a gap above the tab bar.
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: IndexedStack(
        index: _index,
        children: [
          for (var i = 0; i < _pages.length; i++)
            // Android's back gesture reaches the root navigator, which only
            // knows about the shell — so without this, back would close the
            // app while an album was open inside a tab. `enabled` is what
            // stops the two tabs nobody is looking at from answering.
            NavigatorPopHandler(
              enabled: i == _index,
              onPopWithResult: (_) => _navigatorKeys[i].currentState?.maybePop(),
              child: Navigator(
                key: _navigatorKeys[i],
                onGenerateRoute: (settings) => PageRouteBuilder<void>(
                  settings: settings,
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                  pageBuilder: (_, _, _) => _pages[i],
                ),
              ),
            ),
        ],
      ),
      // The mini player sits directly above the tabs, inside the same slot, so
      // the Scaffold treats the whole block as one piece of chrome and the
      // pages never run underneath either half of it.
      //
      // Left and right are handled once here, for the block as a whole: in
      // landscape a notch or sensor housing sits on a side edge, not just the
      // bottom, and the mini player has no safe-area handling of its own —
      // without this its artwork and buttons would run flush under it. Bottom
      // stays false; `_TabBar`'s own `SafeArea(top: false)` below already
      // reserves the home-indicator strip, and it composes safely with this
      // one because a `SafeArea` zeroes out the padding it consumes for
      // whatever is nested inside it, so the same inset is never applied
      // twice.
      bottomNavigationBar: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MiniPlayer(),
            _TabBar(index: _index, onSelect: _select),
          ],
        ),
      ),
    );
  }
}

/// Icon size in the tab bar. A step above the theme's 20: at the bottom of a
/// phone the glyph is doing most of the work and the label is confirming it.
const double _tabIconSize = 23;

/// The tab bar.
///
/// A solid surface and one hairline. There is no blur here and there is not
/// meant to be: a translucent bar over a scrolling list of album artwork means
/// the labels sit on whatever colour happens to be passing underneath, and the
/// design separates chrome from content with surface value instead.
class _TabBar extends StatelessWidget {
  const _TabBar({required this.index, required this.onSelect});

  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final pending = context.select<MobileController, int>(
      (controller) => controller.pendingCount,
    );
    final music = context.music;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: music.playerSurface,
        border: Border(top: BorderSide(color: music.playerBorder)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: AppSizes.tabBarHeight,
          child: Row(
            children: [
              for (var i = 0; i < mobileDestinations.length; i++)
                Expanded(
                  child: _Tab(
                    destination: i == ShellNavigation.libraryTab
                        ? mobileDestinations[i].withBadge(pending)
                        : mobileDestinations[i],
                    selected: i == index,
                    onTap: () => onSelect(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final NavDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.accent : AppColors.textSecondary;

    return Semantics(
      button: true,
      selected: selected,
      // The badge is a number floating beside a glyph; read aloud on its own it
      // is meaningless, so it is spoken as part of the tab instead.
      label: destination.badgeCount > 0
          ? '${destination.label}, ${destination.badgeCount} to download'
          : destination.label,
      // Excluding the children collapses the icon, the badge and the label into
      // one tab — but it also drops the gesture detector's own action, so the
      // tap has to be restated here or the tab cannot be activated by
      // TalkBack or VoiceOver.
      onTap: onTap,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  selected ? destination.selectedIcon : destination.icon,
                  size: _tabIconSize,
                  color: color,
                ),
                if (destination.badgeCount > 0)
                  Positioned(
                    right: -6,
                    top: -3,
                    child: _Badge(count: destination.badgeCount),
                  ),
              ],
            ),
            const SizedBox(height: AppSpace.xxs),
            Text(
              destination.label,
              style: AppType.caption.copyWith(
                color: color,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How many songs are still on their way, on the Library tab.
class _Badge extends StatelessWidget {
  const _Badge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.xxs),
      constraints: const BoxConstraints(minWidth: AppSpace.md),
      decoration: const BoxDecoration(
        color: AppColors.accent,
        borderRadius: AppRadii.allPill,
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        textAlign: TextAlign.center,
        style: AppType.caption.copyWith(
          color: AppColors.textOnAccent,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
