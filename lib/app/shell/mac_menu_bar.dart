import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_info.dart';
import '../../core/services/app_role.dart';
import '../../core/services/player_controller.dart';
import '../../core/utils/external_url.dart';
import '../../desktop/desktop_controller.dart';
import '../theme/platform.dart';
import 'desktop_shell.dart';
import 'nav_destination.dart';

/// The real macOS menu bar, along the top of the screen.
///
/// A Mac application without one reads as a port, and until now that is exactly
/// what this was: the Mac build got the desktop shell, the Apple controls and
/// the ⌘ chords, and then a menu bar containing whatever `flutter create` left
/// in `MainMenu.xib`. The menu bar is the one surface on a Mac that has no
/// counterpart on Windows or Linux — there is nothing to port, only something
/// to add — and it is also the place a Mac user goes to find out what an
/// application can do at all. An empty one answers "not much".
///
/// [PlatformMenuBar] builds a genuine `NSMenu` from a description written in
/// Dart, so none of this needs Swift and none of it lives in `macos/`. As far
/// as Flutter is concerned this widget renders nothing: it returns [child]
/// unchanged and the menu is drawn, keyed and localised by AppKit.
///
/// **Three things about this file are load-bearing.**
///
/// *It does not define a single shortcut of its own.* Every accelerator printed
/// beside a menu item comes from [shellChord], which is the same function
/// `DesktopShell._shortcuts` is built from, and every navigation item raises
/// the same [Intent] the chord raises rather than calling into the shell by
/// some private arrangement. That is the whole design of this file. A menu bar
/// is a *printed claim* about the keyboard — ⌘5 beside Artists says, in
/// writing, that ⌘5 goes to Artists — and a printed claim that is maintained
/// separately from the thing it describes is a claim that will eventually be
/// false. Hand-spelling `SingleActivator(digit5, meta: true)` here would work
/// perfectly on the day it was written and would be wrong the first time a
/// destination is inserted into [desktopGroups].
///
/// *It is gated on [AppPlatform.isMacDevice] and nothing else.* Not
/// [AppPlatform.isCupertino], which is the getter almost every other adaptive
/// site in this app asks: that one answers "should this look like Apple", and
/// it is true on an iPhone, true on a Mac and true on a Windows machine running
/// with `MUSICSYNC_UI=cupertino`. Two of those three have no menu bar. This is
/// one of the few questions in the app that is genuinely about the operating
/// system rather than about styling, which is precisely what `isMacDevice` was
/// added for.
///
/// *There are no icons on any of these items, and that is current rather than
/// lazy.* macOS 26 Tahoe put a glyph beside every menu item and macOS 27 Golden
/// Gate reversed it — icons in menus are used sparingly again, and following
/// the Tahoe pattern now dates an application rather than modernising it. See
/// `docs/apple-design-revamp.md` §3. Flutter's [PlatformMenuItem] has no icon
/// field at all, so the convention is satisfied here by construction; the
/// reason it is written down is that the temptation, when somebody comes back
/// to this file wanting richer menus, is to reach for a plugin that adds one.
///
/// ## Where this may be mounted, which is narrower than it looks
///
/// **Once, high, and somewhere that never moves.** It is wrapped around
/// `_Bootstrap` in `app.dart`, which is `MaterialApp.home` — the highest point
/// in the tree that is still below the providers this widget reads.
///
/// That is not a preference. The platform menu is a singleton for the whole
/// process: `DefaultPlatformMenuDelegate` holds a lock naming the one
/// [BuildContext] allowed to own it, and a second [PlatformMenuBar] claiming it
/// trips a hard assertion in Flutter itself rather than losing quietly. The
/// lock is released in `dispose`, and Flutter does not dispose a deactivated
/// element until the *end* of the frame — so a menu bar that is torn down and
/// rebuilt within one frame claims the lock from its new context while its old
/// one is still holding it, and the app dies on launch.
///
/// Which is exactly what happened when this lived inside `DesktopShell`.
/// [SplashGate] builds `Stack(children: [child, overlay])` while the launch
/// animation is on screen and plain `child` once it has gone, and swapping a
/// `Stack` for a `DesktopShell` at that position is a structural change: the
/// old subtree is deactivated and a fresh one inflated on the same frame. The
/// shell that came back was a different element with a different context, the
/// assertion fired, and the app never reached its window. Nothing about that is
/// specific to the splash — an `IndexedStack`, a route push, or anything else
/// that can rebuild a widget's position in the tree will do the same. So: not
/// inside a shell, not inside a route, not inside anything conditional.
class MacMenuBar extends StatelessWidget {
  const MacMenuBar({required this.child, super.key});

  /// The rest of the window. Returned unchanged on every platform — this widget
  /// draws nothing, on a Mac or anywhere else.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Returning before the inner widget exists, rather than passing a flag into
    // it, is what keeps Windows and Linux from subscribing to the player at
    // all. The menu needs to know whether something is playing and whether
    // shuffle is on; a build that can never show a menu should not be paying
    // for that.
    if (!AppPlatform.isMacDevice) return child;

    // And the desktop role, which is a second question rather than the same one
    // worded differently. A Mac launched with `MUSICSYNC_ROLE=mobile` — the way
    // a two-instance sync test is run on one machine — gets `MobileShell`, four
    // tabs, and no `SelectDestinationIntent` action anywhere in its tree. Every
    // item in the View menu would draw, print a chord, and do nothing. A menu
    // bar that is merely absent is a limitation; one whose entries are inert is
    // a bug report.
    if (!context.read<AppRole>().isDesktop) return child;

    return _MacMenuBar(child: child);
  }
}

/// What the Playback menu needs to know, and no more.
///
/// A record rather than a watch on the whole controller, because records
/// compare by value and `context.select` only rebuilds when one of these five
/// fields actually changes. That matters more here than it looks: the player
/// notifies on position as well as on state, and rebuilding this widget on
/// every tick would re-serialise the entire menu tree across the platform
/// channel several times a second — [PlatformMenuBar] compares its descendants
/// with `listEquals`, and [PlatformMenuItem] does not implement `==`, so every
/// rebuild is a fresh set of menus as far as it is concerned.
typedef MacTransportState = ({
  bool hasTrack,
  bool hasNext,
  bool isPlaying,
  bool shuffle,
  PlayerRepeat repeat,
});

class _MacMenuBar extends StatelessWidget {
  const _MacMenuBar({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final transport = context.select<PlayerController, MacTransportState>(
      (player) => (
        hasTrack: player.hasTrack,
        hasNext: player.hasNext,
        isPlaying: player.isPlaying,
        shuffle: player.shuffle,
        repeat: player.repeat,
      ),
    );

    // Read, not watched: the callbacks below are invoked long after this build
    // has finished, and the controller instance itself never changes.
    final player = context.read<PlayerController>();

    // Nullable rather than a plain `read`, because `SwayveApp` provides a
    // [DesktopController] conditionally — `if (desktop != null)` — and a
    // `ProviderNotFoundError` thrown while building a menu bar would take the
    // window down over a greyed-out File entry. A null callback is how
    // [PlatformMenuItem] spells a disabled item, which is the same mechanism
    // the transport strip uses when there is nothing to skip to.
    final desktop = context.read<DesktopController?>();

    return PlatformMenuBar(
      menus: buildMacMenus(
        transport: transport,
        onPlayPause: player.togglePlayPause,
        onPrevious: player.previous,
        onNext: player.next,
        onToggleShuffle: player.toggleShuffle,
        onCycleRepeat: player.cycleRepeat,
        onAddMusic: desktop?.chooseFolder,
        onHelp: () => openExternalUrl(Uri.https('github.com', kReleaseRepo)),
      ),
      child: child,
    );
  }
}

/// What the application menu is called. AppKit takes the bundle name for the
/// bold first menu regardless of what is written here, but the label is what
/// the tree prints in a diagnostic dump and in the test below.
const _appName = 'Swayve';

/// Builds the menu tree.
///
/// Split out from the widget, and public to the tests, because everything
/// interesting about this file is in the *shape* of what it returns — which
/// items exist, what they are called, which activator is printed beside each
/// one and which intent each one raises. A widget test that had to stand up a
/// [PlayerController] and a [DesktopController] to ask those questions would be
/// testing the provider wiring and answering the structural question by
/// accident.
///
/// [onAddMusic] is nullable because the desktop controller is; a null callback
/// is how [PlatformMenuItem] spells a disabled item, which is the same
/// mechanism the transport strip uses when there is nothing to skip to.
@visibleForTesting
List<PlatformMenuItem> buildMacMenus({
  required MacTransportState transport,
  required VoidCallback onPlayPause,
  required VoidCallback onPrevious,
  required VoidCallback onNext,
  required VoidCallback onToggleShuffle,
  required VoidCallback onCycleRepeat,
  required VoidCallback? onAddMusic,
  required VoidCallback onHelp,
}) {
  return <PlatformMenuItem>[
    PlatformMenu(
      label: _appName,
      menus: <PlatformMenuItem>[
        // The system's own About, Services, Hide and Quit, rather than
        // hand-rolled equivalents. Each of these is one line here and would be
        // a platform channel and a pile of AppKit calls otherwise — and more to
        // the point, the system's versions come with the system's behaviour and
        // the system's translations. A hand-written "Quit Swayve ⌘Q" would be an
        // English string that terminated the isolate; `terminate:` is the item
        // every other Mac application has, in the language the machine is set
        // to, carrying ⌘Q because AppKit put it there.
        const PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.about),
          ],
        ),
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            // Where preferences live on every Mac, and the shell already binds
            // the same chord to the same intent — see `DesktopShell._shortcuts`.
            PlatformMenuItem(
              label: 'Settings…',
              shortcut: shellChord(LogicalKeyboardKey.comma),
              onSelectedIntent: SelectDestinationIntent(
                ShellDestination.settings.index,
              ),
            ),
          ],
        ),
        const PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.servicesSubmenu,
            ),
          ],
        ),
        const PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.hide),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.hideOtherApplications,
            ),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.showAllApplications,
            ),
          ],
        ),
        const PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformProvidedMenuItem(type: PlatformProvidedMenuItemType.quit),
          ],
        ),
      ],
    ),
    PlatformMenu(
      label: 'File',
      menus: <PlatformMenuItem>[
        // Search sits here rather than under an Edit menu because this app has
        // no Edit menu to put it in, and Finder — which also has no Edit menu
        // entry for it — puts Find in File. It raises [OpenSearchIntent] rather
        // than selecting the search destination directly, so that choosing it
        // does what ⌘K has always done: go to Search *and* put the caret in the
        // field. Selecting the destination alone would leave somebody looking
        // at a search page they still have to click into.
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformMenuItem(
              label: 'Search',
              shortcut: shellChord(LogicalKeyboardKey.keyK),
              onSelectedIntent: const OpenSearchIntent(),
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            // The native folder picker, the same one the setup flow and the
            // library settings page open. The ellipsis is not decoration: Apple
            // reserves it for a command that asks a question before it acts,
            // and this one does.
            PlatformMenuItem(label: 'Add Music…', onSelected: onAddMusic),
          ],
        ),
      ],
    ),
    PlatformMenu(
      label: 'Playback',
      menus: <PlatformMenuItem>[
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            // One item that changes its name rather than two that shadow each
            // other, which is what Music.app does and what the transport strip
            // in this app already does with its single play button.
            //
            // Deliberately without a shortcut. Space is what a Mac music player
            // binds this to, and it is the one key this shell has decided it
            // cannot have: `DesktopShell._shortcuts` explains that a bare key
            // is swallowed before the search field, the metadata editors and
            // the folder picker ever see it, so Space would stop typing a space
            // the moment the menu bar existed. An NSMenu key equivalent is
            // matched by AppKit before the keystroke reaches Flutter at all,
            // which makes it a stronger claim on the key than the chord map is,
            // not a weaker one. ⌘-something would be free of that problem and
            // is also not a chord anybody would guess; the media keys are the
            // right answer here and they belong to a separate piece of work.
            PlatformMenuItem(
              label: transport.isPlaying ? 'Pause' : 'Play',
              onSelected: transport.hasTrack ? onPlayPause : null,
            ),
            // ⌘← and ⌘→ rather than the bare arrows, for the reason above and
            // because the arrows have to keep moving the selection inside a
            // track table. Spelled through [shellChord] like everything else,
            // which on a Mac — the only place this menu is ever built — resolves
            // to Command.
            PlatformMenuItem(
              label: 'Previous',
              shortcut: shellChord(LogicalKeyboardKey.arrowLeft),
              onSelected: transport.hasTrack ? onPrevious : null,
            ),
            PlatformMenuItem(
              label: 'Next',
              shortcut: shellChord(LogicalKeyboardKey.arrowRight),
              onSelected: transport.hasNext ? onNext : null,
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            // Both of these are toggles, and [PlatformMenuItem] has no checkmark
            // — there is no `checked` field on it and no way to draw a state
            // marker beside a label. So the label carries the state instead, by
            // naming what selecting the item will *do* rather than what is
            // currently true. "Shuffle" beside no tick is ambiguous in a way
            // "Turn Shuffle Off" cannot be.
            PlatformMenuItem(
              label: transport.shuffle ? 'Turn Shuffle Off' : 'Turn Shuffle On',
              onSelected: onToggleShuffle,
            ),
            // The same trick applied to a three-state control. The label names
            // the next value in the cycle, which is exactly what
            // `PlayerController.cycleRepeat` will move to — and it is the same
            // method the transport strip's repeat button calls, so the two can
            // never disagree about the order.
            PlatformMenuItem(
              label: switch (transport.repeat) {
                PlayerRepeat.off => 'Repeat Queue',
                PlayerRepeat.all => 'Repeat Song',
                PlayerRepeat.one => 'Turn Repeat Off',
              },
              onSelected: onCycleRepeat,
            ),
          ],
        ),
      ],
    ),
    PlatformMenu(
      label: 'View',
      // The nine destinations, in the order the sidebar presents them, with the
      // digit chords the shell already binds. Built from [desktopDestinations]
      // and [shellDigitKeys] rather than written out, so that inserting a
      // destination moves the menu and the keyboard together or moves neither.
      menus: <PlatformMenuItem>[
        for (
          var i = 0;
          i < desktopDestinations.length && i < shellDigitKeys.length;
          i++
        )
          PlatformMenuItem(
            label: desktopDestinations[i].label,
            shortcut: shellChord(shellDigitKeys[i]),
            onSelectedIntent: SelectDestinationIntent(i),
          ),
      ],
    ),
    PlatformMenu(
      label: 'Window',
      // Entirely the system's, and correctly so: every one of these acts on the
      // `NSWindow` rather than on anything Flutter knows about, and every Mac
      // application's Window menu is expected to hold exactly this set.
      menus: const <PlatformMenuItem>[
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.minimizeWindow,
            ),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.zoomWindow,
            ),
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.toggleFullScreen,
            ),
          ],
        ),
        PlatformMenuItemGroup(
          members: <PlatformMenuItem>[
            PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.arrangeWindowsInFront,
            ),
          ],
        ),
      ],
    ),
    PlatformMenu(
      label: 'Help',
      // The one menu in this list with nothing provided behind it: Flutter has
      // no `PlatformProvidedMenuItemType` for Help, because the Mac's Help menu
      // is normally wired to a Help Book in the bundle and there is no Help Book
      // here to wire. A Help menu with one honest entry is better than a Help
      // menu that opens an empty viewer, and better again than no Help menu —
      // macOS puts the menu-search field in this one, so an application without
      // it also has no way to search its own menus.
      menus: <PlatformMenuItem>[
        PlatformMenuItem(label: '$_appName on GitHub', onSelected: onHelp),
      ],
    ),
  ];
}
