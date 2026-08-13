import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../desktop/desktop_controller.dart';
import '../../features/albums/albums_screen.dart';
import '../../features/artists/artists_screen.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/songs_screen.dart';
import '../../features/player/desktop_player_bar.dart';
import '../../features/search/search_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/settings/sound_settings_screen.dart';
import '../../features/sync/desktop_sync_screen.dart';
import '../theme/platform.dart';
import '../theme/responsive.dart';
import '../theme/tokens.dart';
import 'nav_destination.dart';

/// Windows layout: a grouped navigation pane down the side, a content pane that
/// is the only thing that changes, and a transport strip along the bottom.
///
/// Two rules hold the shell together:
///
/// * **The chrome never moves.** Opening an album, an artist or the sound
///   settings routes *inside* the content pane, so the sidebar and the player
///   stay exactly where they were. That's why each destination owns a
///   [Navigator] of its own rather than pushing onto the root one, which would
///   cover the whole window.
/// * **Every destination stays alive.** The pages sit in an [IndexedStack], so
///   scroll positions and half-finished states survive a trip to Settings and
///   back. `NavigationView` alone swaps bodies through an `AnimatedSwitcher`,
///   which disposes the page you just left.
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  /// In the order [desktopGroups] presents them.
  static const _pages = <Widget>[
    HomeScreen(),
    SongsScreen(),
    AlbumsScreen(),
    ArtistsScreen(),
    SearchScreen(),
    DesktopSyncScreen(),
    SoundSettingsScreen(embedded: true),
    SettingsScreen(embedded: true),
  ];

  static const _searchIndex = 4;

  late final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    for (var i = 0; i < _pages.length; i++) GlobalKey<NavigatorState>(),
  ];

  int _index = 0;

  void _select(int index) {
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
    // Only the one field the chrome actually shows, not the whole controller.
    //
    // Watching the controller wholesale rebuilt this method — and with it the
    // navigation view and all eight page navigators inside the IndexedStack —
    // on every notification, including each tick of a scan. Rebuilding that many
    // navigators reparents the semantics tree, which is precisely what the
    // Windows accessibility bridge cannot reconcile, so a scan buried the log in
    // AXTree failures and the window stopped painting updates until a navigation
    // forced a fresh frame. Selecting a single value means scan progress no
    // longer touches the chrome at all.
    final deviceName = context.select<DesktopController, String>(
      (desktop) => desktop.identity.name,
    );
    final compact = Responsive.of(context) != ScreenSize.wide;

    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.keyK, control: true):
            const _OpenSearchIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _OpenSearchIntent: CallbackAction<_OpenSearchIntent>(
            onInvoke: (_) {
              _select(_searchIndex);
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
                  child: fluent.NavigationView(
                    pane: fluent.NavigationPane(
                      selected: _index,
                      onChanged: _select,
                      // A narrow window collapses to icons; a wide one shows
                      // labels. WinUI's `auto` would decide from the window
                      // width alone, which disagrees with the breakpoints the
                      // rest of the app already lays itself out on.
                      displayMode: compact
                          ? fluent.PaneDisplayMode.compact
                          : fluent.PaneDisplayMode.expanded,
                      size: const fluent.NavigationPaneSize(
                        openWidth: AppSizes.desktopRailWidth,
                        compactWidth: AppSizes.desktopRailCompact,
                      ),
                      header: _Brand(deviceName: deviceName),
                      items: [
                        for (final group in desktopGroups) ...[
                          if (group.header != null) ...[
                            fluent.PaneItemSeparator(
                              color: AppColors.border,
                            ),
                            // Not `PaneItemHeader`: the expanded pane doesn't
                            // draw those, so the labels never appeared. The
                            // widget adapter is the one thing the pane renders
                            // verbatim, which the footer card already proves.
                            fluent.PaneItemWidgetAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  AppSpacing.md,
                                  AppSpacing.md,
                                  AppSpacing.md,
                                  AppSpacing.xs,
                                ),
                                child: Text(
                                  group.header!,
                                  style: AppText.eyebrow,
                                ),
                              ),
                            ),
                          ],
                          for (final destination in group.destinations)
                            fluent.PaneItem(
                              // One icon, not a filled variant for the selected
                              // state: WinUI marks selection with the accent bar
                              // beside the item and tints the icon, and swapping
                              // the glyph as well reads as two things happening
                              // at once.
                              icon: Icon(destination.icon, size: 18),
                              title: Text(destination.label),
                              body: const SizedBox.shrink(),
                            ),
                        ],
                      ],
                      footerItems: [
                        fluent.PaneItemWidgetAdapter(
                          child: _SyncStatusCard(compact: compact),
                        ),
                      ],
                    ),
                    // `body` on each item is ignored while this is set — the
                    // stack below owns the pages, and with them their state.
                    paneBodyBuilder: (item, child) => IndexedStack(
                      index: _index,
                      children: [
                        for (var i = 0; i < _pages.length; i++)
                          // Keeping every destination alive is what preserves
                          // its scroll position — but alive must not mean
                          // *running*. Without this, a spinner on a page nobody
                          // is looking at keeps ticking, and every one of those
                          // frames rebuilds a subtree that is never painted.
                          //
                          // Gating semantics here as well was tried and made
                          // things measurably worse: toggling `ExcludeSemantics`
                          // as the selection moves is itself a structural change
                          // the Windows accessibility bridge cannot reconcile,
                          // and it turned a handful of complaints per session
                          // into dozens. `IndexedStack` already keeps hidden
                          // children out of the semantics walk.
                          TickerMode(
                            enabled: i == _index,
                            child: Navigator(
                              key: _navigatorKeys[i],
                              onGenerateRoute: (settings) => PageRouteBuilder(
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
                ),
                const DesktopPlayerBar(),
              ],
            ),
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

/// `fluent.Tooltip`, except its hover popup is skipped on real Windows.
///
/// That popup is what corrupts the Windows accessibility tree until the
/// process crashes — see [AppPlatform.isWindowsDevice]. Narrator still gets
/// the words, carried on the semantics node's own tooltip property.
Widget _windowsSafeTooltip({required String message, required Widget child}) {
  if (AppPlatform.isWindowsDevice) {
    return Semantics(tooltip: message, child: child);
  }
  return fluent.Tooltip(message: message, child: child);
}

/// The pane header.
///
/// Only ever drawn by the expanded pane — WinUI hides the header entirely when
/// the pane collapses to icons, leaving just the toggle button, so there is no
/// compact case to handle here.
class _Brand extends StatelessWidget {
  const _Brand({required this.deviceName});

  final String deviceName;

  /// The header's height belongs to the navigation view, not to us, and it is
  /// one line tall. The brand has to fit inside that rather than assume the
  /// room a hand-built sidebar could give itself.
  static const double _height = 28;

  @override
  Widget build(BuildContext context) {
    return _windowsSafeTooltip(
      // The device name is what phones see when they pair. It doesn't earn a
      // permanent line in one-line-tall chrome, but it's worth a hover — and
      // Settings states it in full.
      message: 'Shared as "$deviceName"',
      child: Row(
        children: [
          Container(
            width: _height,
            height: _height,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [AppColors.accentLight, AppColors.accent],
              ),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: const Icon(
              Icons.graphic_eq_rounded,
              color: Colors.white,
              size: 16,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          const Expanded(
            child: Text(
              'Music Sync',
              style: AppText.titleMd,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// The sync state, as a card at the foot of the pane.
///
/// A card rather than loose text: it is the one piece of live status in the
/// chrome, and giving it an edge stops it reading as a stray caption below the
/// navigation.
class _SyncStatusCard extends StatelessWidget {
  const _SyncStatusCard({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    // Records compare by value, so this rebuilds when the sharing state changes
    // and stays put through the scan traffic the rest of the controller emits.
    final (running, port, address) =
        context.select<DesktopController, (bool, int?, String?)>(
      (desktop) =>
          (desktop.isServerRunning, desktop.serverPort, desktop.primaryAddress),
    );
    final color = running ? AppColors.success : AppColors.danger;

    final dot = Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    );

    if (compact) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: _windowsSafeTooltip(
          message: running ? 'Sharing on port $port' : 'Library not shared',
          child: Center(child: dot),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.md,
      ),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: AppRadius.allMd,
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      dot,
                      const SizedBox(width: AppSpacing.sm),
                      Flexible(
                        child: Text(
                          running ? 'Ready to sync' : 'Not sharing',
                          style: AppText.label.copyWith(color: color),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  if (running && address != null) ...[
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      '$address:$port',
                      style: AppText.caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            Icon(
              running ? Icons.wifi_rounded : Icons.wifi_off_rounded,
              size: 18,
              color: running ? AppColors.success : AppColors.textTertiary,
            ),
          ],
        ),
      ),
    );
  }
}
