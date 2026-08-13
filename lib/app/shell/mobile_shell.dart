import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../features/home/home_screen.dart';
import '../../features/library/library_screen.dart';
import '../../features/player/mini_player.dart';
import '../../features/search/search_screen.dart';
import '../../core/services/player_controller.dart';
import '../../core/widgets/adaptive.dart';
import '../../mobile/mobile_controller.dart';
import '../router.dart';
import '../theme/platform.dart';
import '../theme/tokens.dart';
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
    final frosted = AppPlatform.isCupertino;

    // The mini player comes and goes with the queue, and while it is there it
    // covers the bottom of every list behind it. Only the one field, so
    // starting a song doesn't rebuild the shell on every position tick.
    final playerShowing = context.select<PlayerController, bool>(
      (player) => player.current != null,
    );

    // What the chrome hides. On iOS the pages run full height under a frosted
    // bar, so they have to be told; elsewhere the Scaffold has already taken
    // the room out of the body and adding it again would leave a gap.
    final chromeInset = frosted
        ? AppSizes.bottomNavHeight +
            (playerShowing ? AppSizes.miniPlayerHeight + AppSpacing.xs * 2 : 0)
        : 0.0;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      extendBody: frosted,
      body: MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: MediaQuery.paddingOf(context).copyWith(
            bottom: MediaQuery.paddingOf(context).bottom + chromeInset,
          ),
        ),
        child: IndexedStack(
          index: _index,
          children: [
            for (var i = 0; i < _pages.length; i++)
              // Android's back gesture reaches the root navigator, which only
              // knows about the shell — so without this, back would close the
              // app while an album was open inside a tab. `enabled` is what
              // stops the two tabs nobody is looking at from answering.
              NavigatorPopHandler(
                enabled: i == _index,
                onPopWithResult: (_) =>
                    _navigatorKeys[i].currentState?.maybePop(),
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
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MiniPlayer(),
          _TabBar(index: _index, onSelect: _select),
        ],
      ),
    );
  }
}

class _TabBar extends StatelessWidget {
  const _TabBar({required this.index, required this.onSelect});

  final int index;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final pending = context.select<MobileController, int>(
      (controller) => controller.pendingCount,
    );

    return AdaptiveChrome(
      border: const Border(top: BorderSide(color: AppColors.border)),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: AppSizes.bottomNavHeight,
          child: Row(
            children: [
              for (var i = 0; i < mobileDestinations.length; i++)
                Expanded(
                  child: _Tab(
                    destination: i == 1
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
    final color = selected ? AppColors.accent : AppColors.textTertiary;

    return GestureDetector(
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
                size: 23,
                color: color,
              ),
              if (destination.badgeCount > 0)
                Positioned(
                  right: -6,
                  top: -3,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    constraints: const BoxConstraints(minWidth: 15),
                    decoration: const BoxDecoration(
                      color: AppColors.accent,
                      borderRadius: AppRadius.allPill,
                    ),
                    child: Text(
                      destination.badgeCount > 99
                          ? '99+'
                          : '${destination.badgeCount}',
                      textAlign: TextAlign.center,
                      style: AppText.caption.copyWith(
                        color: Colors.white,
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            destination.label,
            style: AppText.caption.copyWith(
              color: color,
              fontSize: 10.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
