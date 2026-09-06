import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../design/design.dart';
import '../../features/albums/albums_screen.dart';
import '../../features/artists/artists_screen.dart';
import '../../features/explore/libraries_screen.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/songs_screen.dart';
import '../../features/player/desktop_player_bar.dart';
import '../../features/player/now_playing_panel.dart';
import '../../features/search/search_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/settings/sound_settings_screen.dart';
import '../../features/sync/desktop_sync_screen.dart';
import '../router.dart';
import '../theme/platform.dart';
import 'desktop_sidebar.dart';
import 'desktop_top_bar.dart';
import 'nav_destination.dart';

/// Desktop layout.
///
/// ```text
/// ┌──────────────────────────────────────────────┐
/// │            search              this computer │  top bar
/// ├────────┬───────────────────────┬─────────────┤
/// │ side   │ content               │ now playing │
/// │ bar    │ (the only thing that  │ (optional)  │
/// │        │  navigation changes)  │             │
/// ├────────┴───────────────────────┴─────────────┤
/// │ transport                                    │
/// └──────────────────────────────────────────────┘
/// ```
///
/// Four rules hold it together:
///
/// * **The chrome never moves.** Opening an album, an artist or the metadata
///   editor routes *inside* the content region, so the sidebar, the panel and
///   the transport stay exactly where they were. That's why each destination
///   owns a [Navigator] of its own rather than pushing onto the root one, which
///   would cover the whole window.
/// * **Every destination stays alive.** The pages sit in an [IndexedStack], so
///   scroll positions and half-finished states survive a trip to Settings and
///   back.
/// * **The content is the panel; everything around it is the page.** The
///   sidebar and the top bar sit directly on the canvas with no surface behind
///   them. What is raised is the region you are reading, which is what resolves
///   a window of near-identical values into a foreground and a margin. The
///   trick survives the light ground because it never depended on the greys
///   being dark — only on there being one step between the canvas and the
///   surface, and the light ground keeps that step (see [GroundPalette.light]).
/// * **The sidebar is not a control panel.** It is drawn here rather than taken
///   from a widget library: every navigation component on offer stops at a list
///   of labels, and half of this one is album covers.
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
    // A placeholder, and the only entry here that is never built: [_Content]
    // substitutes `SearchScreen(key: _searchKey)` at this index, for the reason
    // written there. It stays in the list because the list's *shape* is the
    // contract — its length gives out the navigator keys and the digit
    // shortcuts, and it has to line up with [desktopGroups] entry for entry.
    SearchScreen(),
    SongsScreen(),
    AlbumsScreen(),
    ArtistsScreen(),
    LibrariesScreen(embedded: true),
    SoundSettingsScreen(embedded: true),
    DesktopSyncScreen(),
    SettingsScreen(embedded: true),
  ];

  // Named rather than numbered, so inserting a destination cannot silently
  // point a shortcut at the wrong page. `ShellDestination` is declared beside
  // [desktopGroups], in the order that list flattens to.
  static final _searchIndex = ShellDestination.search.index;
  static final _soundIndex = ShellDestination.sound.index;
  static final _settingsIndex = ShellDestination.settings.index;

  late final List<GlobalKey<NavigatorState>> _navigatorKeys = [
    for (var i = 0; i < _pages.length; i++) GlobalKey<NavigatorState>(),
  ];

  /// Reaches into the search screen to put the caret in its field, so the top
  /// bar's search control and the search chord both land somebody able to
  /// type.
  final _searchKey = GlobalKey<SearchScreenState>();

  /// Every shortcut carries a modifier, deliberately.
  ///
  /// A bare key here would be swallowed before the search field, the metadata
  /// editors or the folder picker ever saw it — Space would stop typing a space
  /// and start pausing the music. Anything reachable from the sidebar is worth
  /// a modified combination and nothing more.
  ///
  /// *Which* modifier is a second question, and it is [shellChord]'s: Ctrl on
  /// Windows and Linux, Command on an Apple platform, because on a Mac Ctrl+K
  /// is not the shortcut anybody reaches for and Ctrl+comma is not where
  /// preferences live.
  late final Map<ShortcutActivator, Intent> _shortcuts = {
    shellChord(LogicalKeyboardKey.keyK): const OpenSearchIntent(),
    // Where a preferences window lives on every desktop in the world.
    shellChord(LogicalKeyboardKey.comma): SelectDestinationIntent(
      _settingsIndex,
    ),
    for (var i = 0; i < _pages.length && i < shellDigitKeys.length; i++)
      shellChord(shellDigitKeys[i]): SelectDestinationIntent(i),
  };

  int _index = 0;

  @override
  void initState() {
    super.initState();
    // Names the selected destination's navigator as the one to push into, and
    // the desktop needs this every bit as much as the phone does.
    //
    // It is tempting to think it doesn't. Each destination owns a navigator, so
    // `Navigator.of(context)` inside a page already lands in the right one, and
    // `AppNavigator._push` falls back to exactly that when nobody has
    // registered. But half the callers are not inside a page. The sidebar's
    // Recent album rail, the now playing panel's artist link, its "About the
    // artist" card and its "Details" card are all siblings of the content
    // region in the Row below — `Navigator.of` from their context finds no
    // destination navigator on the way up and hands back the root one, and a
    // page pushed there covers the top bar, the sidebar, the panel and the
    // transport strip. That is this layout's first rule broken by four of its
    // own controls. Registering here is what makes "the chrome never moves"
    // true on the desktop and not just on the phone.
    ShellNavigation.register(this, () => _navigatorKeys[_index].currentState);
    // Lets a page inside the shell send somebody to another destination —
    // Home's section headings do — without either of them holding an index.
    ShellNavigation.registerTabs(this, _select);
  }

  @override
  void dispose() {
    // Ownership-checked: see `ShellNavigation.unregister`'s doc for why an
    // unguarded clear here would be a real hazard rather than a hypothetical
    // one — confirmed live on `MobileShell`, which this shell mirrors.
    ShellNavigation.unregister(this);
    ShellNavigation.unregisterTabs(this);
    super.dispose();
  }

  /// Whether the now playing panel is showing.
  ///
  /// Off until asked for, and remembered only for the life of the window. It is
  /// a reference panel rather than a mode: somebody who wants it open leaves it
  /// open, and somebody who has never pressed the button has never had a third
  /// of their window taken by something they did not ask for.
  bool _panelOpen = false;

  void _select(int index) {
    // `mounted` because this is handed to [ShellNavigation], a static registry
    // that outlives any particular shell — so the call can in principle arrive
    // after this one is gone, and `setState` on a dead State throws.
    if (index < 0 || index >= _pages.length || !mounted) return;
    if (index == _index) {
      // Selecting the destination you are already on returns it to its root,
      // which is what a second click on a sidebar entry means everywhere else.
      _navigatorKeys[index].currentState?.popUntil((route) => route.isFirst);
      return;
    }
    setState(() => _index = index);
  }

  /// Goes to search *and* puts the caret in its field.
  ///
  /// The focus request is deferred by a frame: on the first press the search
  /// screen has never been laid out — `IndexedStack` builds its children but
  /// the field's focus node is not attached until the frame it is shown in, and
  /// asking before then quietly does nothing.
  void _openSearch() {
    _select(_searchIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _searchKey.currentState?.focusField();
    });
  }

  @override
  Widget build(BuildContext context) {
    // Nothing in this method reads a controller.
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

    // The panel is the first thing to go when the window is too narrow to hold
    // three columns. It is not closed — reopening the window brings it back —
    // it simply isn't drawn, because a 320pt panel beside a 400pt content
    // region is two cramped columns rather than one good one.
    final showPanel = _panelOpen && breakpoint.isAtLeastExpanded;

    // The `Focus` below is what the Mac menu bar reaches this shell through,
    // and it is worth knowing that from here rather than only from
    // `mac_menu_bar.dart`. A menu item's `onSelectedIntent` is dispatched with
    // `Actions.maybeInvoke` against the *primary focus*'s context — not against
    // the menu bar's own, which is why the menu bar is mounted at the top of
    // the app and this shell still answers it. Removing the autofocus here, or
    // moving these actions below whatever ends up holding focus, would leave
    // View → Artists doing nothing at all while ⌘5 went on working.
    return Shortcuts(
      shortcuts: _shortcuts,
      child: Actions(
        actions: <Type, Action<Intent>>{
          OpenSearchIntent: CallbackAction<OpenSearchIntent>(
            onInvoke: (_) {
              _openSearch();
              return null;
            },
          ),
          SelectDestinationIntent: CallbackAction<SelectDestinationIntent>(
            onInvoke: (intent) {
              _select(intent.index);
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: context.music.canvas,
            body: SafeArea(
              // The one screen in the app that draws *into* the Mac's
              // titlebar strip rather than below it, which is why it turns
              // the top inset off rather than reading it.
              //
              // `app.dart` publishes the titlebar height into
              // `MediaQuery.padding.top` so that every full-window screen —
              // setup, the introduction — clears the traffic lights by having
              // a `SafeArea` at all. Honouring it here would open a dead band
              // above the top bar and push a 60pt strip down to 88, on the
              // one platform whose own apps do the opposite: Music, Finder
              // and Safari all run their toolbar *through* the titlebar row.
              // So the bar sits at the top of the window and clears the
              // buttons sideways instead — see `DesktopTopBar`, which
              // reserves their width at both ends so the search control stays
              // centred on the window while it does.
              //
              // Gated on the platform rather than turned off outright,
              // because "ignore the inset" and "ignore the Mac's titlebar"
              // are the same sentence only on a Mac. Windows and Linux
              // publish nothing at the top edge, so they read the same either
              // way — but this shell is also what `AppRole.desktop` builds on
              // an iPad, where the inset is a status bar and running the
              // search control underneath it is not a design.
              top: !AppPlatform.isMacDevice,
              bottom: false,
              child: Column(
                children: [
                  DesktopTopBar(onSearch: _openSearch),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DesktopSidebar(
                          index: _index,
                          collapsed: collapsed,
                          onSelect: _select,
                        ),
                        Expanded(
                          child: _Panel(
                            child: _Content(
                              index: _index,
                              maxWidth: Layout.maxContentWidth(breakpoint),
                              navigatorKeys: _navigatorKeys,
                              pages: _pages,
                              searchKey: _searchKey,
                              searchIndex: _searchIndex,
                            ),
                          ),
                        ),
                        if (showPanel)
                          SizedBox(
                            width: NowPlayingPanel.width,
                            child: _Panel(
                              child: NowPlayingPanel(
                                onClose: () =>
                                    setState(() => _panelOpen = false),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  // Full width, under all three columns: the transport is the
                  // one thing that belongs to the whole window rather than to
                  // whatever page is showing.
                  DesktopPlayerBar(
                    onOpenSound: () => _select(_soundIndex),
                    onToggleNowPlaying: () =>
                        setState(() => _panelOpen = !_panelOpen),
                    nowPlayingOpen: showPanel,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A raised region with rounded corners, sitting on the canvas.
///
/// The content and the now playing panel are the two of them. The rounding is
/// [AppRadii.large] and no larger: this is a panel on a page, and a 24pt radius
/// on a full-height column is the single most reliable way to make an
/// application look like a template.
class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: AppSpace.xs, bottom: AppSpace.xs),
      child: ClipRRect(
        borderRadius: AppRadii.allLarge,
        child: ColoredBox(color: context.music.surface, child: child),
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
    required this.searchKey,
    required this.searchIndex,
  });

  final int index;

  /// Where the content stops growing. On a 3440px display a track table run
  /// full width puts the title a foot away from the duration; past this the
  /// canvas keeps going and the content does not.
  final double maxWidth;

  final List<GlobalKey<NavigatorState>> navigatorKeys;
  final List<Widget> pages;

  /// Attached to the search screen so the shell can focus its field.
  final GlobalKey<SearchScreenState> searchKey;
  final int searchIndex;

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
                      // Not `pages[i]` at the search index, and the difference
                      // is load-bearing. The search chord and the top bar's
                      // search control both put the caret in the search field,
                      // which
                      // the shell can only reach through a [GlobalKey] on the
                      // live element — and that key belongs to one shell
                      // instance while `pages` is `static const`, so it cannot
                      // be written into the list. Substituting here is how it
                      // gets attached, to exactly one element. "Simplifying"
                      // this to `pages[i]` compiles, reads tidier, and quietly
                      // breaks the handoff: `currentState` is null,
                      // `focusField` does nothing, and nothing fails.
                      pageBuilder: (_, _, _) => i == searchIndex
                          ? SearchScreen(key: searchKey)
                          : pages[i],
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

/// One of the shell's navigation chords, spelled the way this platform spells
/// its chords.
///
/// Windows and Linux hold Ctrl for an application's own commands; Apple holds
/// Command, and has since before either of the other two existed. Ctrl on a Mac
/// is not a spare modifier either — the system reads Ctrl+key combinations as
/// emacs-style text editing inside any field — so binding these to it there is
/// not merely unfamiliar, it is standing on something.
///
/// This was a real defect rather than a nicety. `_Shortcut` in
/// `desktop_top_bar.dart` has always printed `⌘K` when the interface follows
/// Apple's conventions, so the hint on the search control promised a chord that
/// was never bound and the chord that worked was never printed. Both halves ask
/// [AppPlatform.isCupertino] and no other question, which is what keeps them
/// from drifting apart again — including under `MUSICSYNC_UI=cupertino`, where
/// a Windows machine previewing the Apple layout is shown ⌘K and given ⌘K.
///
/// Not `isAppleDevice`: the label is a styling decision, so the binding under
/// it has to be one as well or the preview goes back to lying.
///
/// It used to be `@visibleForTesting`, which said "nothing outside this file
/// binds a shell chord". That stopped being true when the Mac gained a menu
/// bar: `mac_menu_bar.dart` prints an accelerator beside every navigation item
/// and has to print the one that is genuinely bound, so it asks this function
/// the same question the shell asks it. That is the point of calling it rather
/// than a widening to be tidied up later — a second spelling of Command in a
/// second file is exactly the drift this function was written to end.
SingleActivator shellChord(LogicalKeyboardKey key) => SingleActivator(
  key,
  control: !AppPlatform.isCupertino,
  meta: AppPlatform.isCupertino,
);

/// The digits, in destination order. Listed rather than computed because
/// [LogicalKeyboardKey] has no "the nth digit" accessor. What they are pressed
/// with is [shellChord]'s business, not this list's.
///
/// Top-level rather than private to the shell's state, because the Mac menu bar
/// has to print ⌘1 beside Home and ⌘9 beside Settings and must be printing the
/// chord that is actually bound. Two lists would be two lists to keep in step,
/// and the failure would be silent: a menu that advertises ⌘5 for Artists while
/// the keyboard still answers ⌘5 with Libraries is worse than a menu with no
/// shortcuts printed on it at all.
const shellDigitKeys = <LogicalKeyboardKey>[
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6,
  LogicalKeyboardKey.digit7,
  LogicalKeyboardKey.digit8,
  LogicalKeyboardKey.digit9,
];

/// Raised by ⌘K — Ctrl+K away from Apple — so the shortcut printed on the top
/// bar is real.
///
/// Public for the same reason [SelectDestinationIntent] is: the Mac menu bar
/// raises it rather than calling anything of its own. See that class for why
/// that distinction matters.
class OpenSearchIntent extends Intent {
  const OpenSearchIntent();
}

/// Raised by the nine digit chords and the comma one. See [shellChord] for
/// which modifier holds them down.
///
/// Public rather than private to this file because `mac_menu_bar.dart` hands
/// exactly these intents to `PlatformMenuItem.onSelectedIntent`, so choosing
/// View → Artists and pressing ⌘5 arrive at the shell as the same request and
/// are answered by the same [Action]. The alternative — handing the menu a
/// callback into the shell — would have worked equally well on the day it was
/// written and then drifted, because there would be two paths to keep correct
/// instead of one. A menu that disagrees with the keyboard is worse than no
/// menu, and this is the cheapest way to make that disagreement impossible.
class SelectDestinationIntent extends Intent {
  const SelectDestinationIntent(this.index);

  final int index;
}
