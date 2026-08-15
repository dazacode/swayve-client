import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../design/design.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/library_screen.dart';
import '../../features/player/mini_player.dart';
import '../../features/search/search_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../mobile/mobile_controller.dart';
import '../router.dart';
import 'nav_destination.dart';

/// Phone layout: four tabs, a floating player card above the tab bar, and sync
/// tucked away behind the home screen's status chip.
///
/// The rule that shapes it — the same one the desktop shell follows — is that
/// **the chrome never moves**. Opening an album or an artist routes *inside*
/// the current tab, so the player and the tabs stay where they are. That is
/// what each tab owning its own [Navigator] buys: pushing onto the root
/// navigator instead would cover the whole screen and take the player with it,
/// which is exactly what a music app must not do. You should be able to walk
/// the whole library with a song playing and never lose sight of it.
///
/// Only the deliberately modal screens — Now Playing, pairing — go to the root
/// navigator, because covering everything is the point of those.
///
/// Settings is now one of the four rather than a push from a glyph in the
/// corner of Home; the reasoning for that lives beside [mobileDestinations],
/// which is also where the ordering that keeps `ShellNavigation`'s index
/// constants correct is written down.
class MobileShell extends StatefulWidget {
  const MobileShell({super.key});

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> with WidgetsBindingObserver {
  int _index = 0;

  /// In the order [mobileDestinations] presents them, which is the contract
  /// between this list and the tab bar.
  static const _pages = <Widget>[
    HomeScreen(),
    LibraryScreen(),
    SearchScreen(),
    // `embedded` exactly as [DesktopShell] passes it, and for the same two
    // reasons: the flag drops the screen's own `Scaffold`, which here would be
    // a second one inside this one, and its back button, which a tab root has
    // nothing to point at — it *is* the bottom of its stack. Settings pushed
    // from Home still passes `embedded: false` and still gets both, because
    // that copy really does have somewhere to go back to.
    SettingsScreen(embedded: true),
  ];

  late final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    for (var i = 0; i < _pages.length; i++) GlobalKey<NavigatorState>(),
  ];

  @override
  void initState() {
    super.initState();
    // The tab bar draws [mobileDestinations] and this list answers for it, so
    // the two lengths are a contract rather than a coincidence. A destination
    // added without a page is a RangeError on first tap; a page added without a
    // destination is a screen nobody can reach and nothing at all to see.
    assert(
      _pages.length == mobileDestinations.length,
      'Every mobile destination needs a page behind it.',
    );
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
      backgroundColor: context.music.canvas,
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
      // The player sits directly above the tabs, inside the same slot, so the
      // Scaffold treats the whole block as one piece of chrome and the pages
      // never run underneath either half of it.
      //
      // That still holds now that the player is an inset card rather than a
      // full-bleed strip, and it is worth saying why, because "floating" sounds
      // like it should mean "over the content". It does not: the card is in the
      // `bottomNavigationBar` slot, so the Scaffold takes its full height —
      // gaps included — out of the body, and what shows through around it is
      // the Scaffold's own canvas rather than the last row of a list. Nothing
      // is hidden behind it, which is the same reason there is still no
      // `extendBody` above.
      //
      // Left and right are handled once here, for the block as a whole. This
      // was written for the strip and needed re-reading rather than reusing,
      // because the card's own inset looks like it might have replaced it. It
      // has not: in landscape a notch or sensor housing sits on a side edge and
      // is several times [AppSpace.sm] wide, so a 12pt gutter would put the
      // artwork under the cutout instead of beside it. Keeping the inset here
      // rather than inside the card also means the card and the tab bar measure
      // from the same edge, which is the only reason the gap around the card
      // reads as a gap and not as a misalignment.
      //
      // Bottom stays false; `_TabBar`'s own `SafeArea(top: false)` below
      // already reserves the home-indicator strip, and it composes safely with
      // this one because a `SafeArea` zeroes out the padding it consumes for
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
///
/// It keeps [MusicTheme.playerSurface] even though the player above it no
/// longer does. That is not leftover: the bar is still the quiet half of this
/// block, and one step off the canvas is what a piece of furniture standing
/// under a saturated card should be. Giving both of them the accent would leave
/// the phone with no chrome at all, only a coloured region at the bottom of the
/// screen.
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
    final music = context.music;
    final color = selected ? music.accent : music.textSecondary;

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
      decoration: BoxDecoration(
        color: context.music.accentField,
        borderRadius: AppRadii.allPill,
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        textAlign: TextAlign.center,
        style: AppType.caption.copyWith(
          color: context.music.onAccentField,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
