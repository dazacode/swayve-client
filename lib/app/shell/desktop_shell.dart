import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../desktop/desktop_controller.dart';
import '../../features/albums/albums_screen.dart';
import '../../features/artists/artists_screen.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/songs_screen.dart';
import '../../features/player/desktop_player_bar.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/sync/desktop_sync_screen.dart';
import '../theme/responsive.dart';
import '../theme/tokens.dart';
import 'nav_destination.dart';

/// Windows layout: a persistent sidebar, a wide content pane and a transport
/// strip along the bottom. Deliberately not the phone layout stretched out.
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  int _index = 0;

  static const _pages = <Widget>[
    HomeScreen(),
    SongsScreen(),
    AlbumsScreen(),
    ArtistsScreen(),
    DesktopSyncScreen(),
    SettingsScreen(embedded: true),
  ];

  void _goTo(int index) => setState(() => _index = index);

  @override
  Widget build(BuildContext context) {
    final compactRail = Responsive.of(context) != ScreenSize.wide;

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                _Sidebar(
                  index: _index,
                  onSelect: _goTo,
                  compact: compactRail,
                ),
                Expanded(
                  child: ClipRect(
                    child: IndexedStack(index: _index, children: _pages),
                  ),
                ),
              ],
            ),
          ),
          const DesktopPlayerBar(),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.index,
    required this.onSelect,
    required this.compact,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();

    return AnimatedContainer(
      duration: AppMotion.normal,
      curve: AppMotion.curve,
      width: compact ? AppSizes.desktopRailCompact : AppSizes.desktopRailWidth,
      decoration: const BoxDecoration(
        color: AppColors.chrome,
        border: Border(right: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Brand(compact: compact, deviceName: desktop.identity.name),
          const SizedBox(height: AppSpacing.lg),
          for (var i = 0; i < desktopDestinations.length; i++)
            _RailItem(
              destination: desktopDestinations[i],
              selected: i == index,
              compact: compact,
              onTap: () => onSelect(i),
            ),
          const Spacer(),
          _ServerStatusFooter(compact: compact),
        ],
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand({required this.compact, required this.deviceName});

  final bool compact;
  final String deviceName;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [AppColors.accent, AppColors.accentPressed],
              ),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: const Icon(Icons.graphic_eq_rounded,
                color: Colors.white, size: 19),
          ),
          if (!compact) ...[
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Music Sync', style: AppText.titleSm),
                  Text(
                    deviceName,
                    style: AppText.caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RailItem extends StatefulWidget {
  const _RailItem({
    required this.destination,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  final NavDestination destination;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  State<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends State<_RailItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final color = widget.selected
        ? AppColors.textPrimary
        : (_hovered ? AppColors.textSecondary : AppColors.textTertiary);

    final content = Row(
      mainAxisAlignment:
          widget.compact ? MainAxisAlignment.center : MainAxisAlignment.start,
      children: [
        Icon(
          widget.selected
              ? widget.destination.selectedIcon
              : widget.destination.icon,
          size: 20,
          color: widget.selected ? AppColors.accent : color,
        ),
        if (!widget.compact) ...[
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              widget.destination.label,
              style: AppText.label.copyWith(color: color),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: AnimatedContainer(
            duration: AppMotion.fast,
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? AppSpacing.sm : AppSpacing.md,
              vertical: AppSpacing.md - 2,
            ),
            decoration: BoxDecoration(
              color: widget.selected
                  ? AppColors.accentWash
                  : (_hovered ? AppColors.surfaceHover : Colors.transparent),
              borderRadius: AppRadius.allSm,
            ),
            child: widget.compact
                ? Tooltip(message: widget.destination.label, child: content)
                : content,
          ),
        ),
      ),
    );
  }
}

class _ServerStatusFooter extends StatelessWidget {
  const _ServerStatusFooter({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final running = desktop.isServerRunning;

    final dot = Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: running ? AppColors.success : AppColors.danger,
      ),
    );

    if (compact) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Tooltip(
          message: running
              ? 'Sharing on port ${desktop.serverPort}'
              : 'Library not shared',
          child: Center(child: dot),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              dot,
              const SizedBox(width: AppSpacing.sm),
              Text(
                running ? 'Ready to sync' : 'Not sharing',
                style: AppText.caption.copyWith(
                  color: running ? AppColors.success : AppColors.danger,
                ),
              ),
            ],
          ),
          if (running && desktop.primaryAddress != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${desktop.primaryAddress}:${desktop.serverPort}',
              style: AppText.caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }
}
