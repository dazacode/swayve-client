import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../features/home/home_screen.dart';
import '../../features/library/library_screen.dart';
import '../../features/player/mini_player.dart';
import '../../features/search/search_screen.dart';
import '../../core/widgets/adaptive.dart';
import '../../mobile/mobile_controller.dart';
import '../theme/platform.dart';
import '../theme/tokens.dart';
import 'nav_destination.dart';

/// Phone layout: three tabs, a mini player above the tab bar, and sync tucked
/// away behind the home screen's status chip.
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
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

    return Scaffold(
      backgroundColor: AppColors.canvas,
      // A frosted bar is only worth having if something passes underneath it,
      // so on iOS the pages run the full height and lists are given the tab
      // bar's height as extra bottom inset instead of being cut short by it.
      extendBody: frosted,
      body: MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: MediaQuery.paddingOf(context).copyWith(
            bottom: MediaQuery.paddingOf(context).bottom +
                (frosted ? AppSizes.bottomNavHeight : 0),
          ),
        ),
        child: IndexedStack(index: _index, children: _pages),
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MiniPlayer(),
          _TabBar(
            index: _index,
            onSelect: (next) => setState(() => _index = next),
          ),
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
