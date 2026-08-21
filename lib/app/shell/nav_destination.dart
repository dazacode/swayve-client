import 'package:material_ui/material_ui.dart';

/// One entry in the desktop sidebar or the mobile tab bar.
class NavDestination {
  const NavDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    this.badgeCount = 0,
    this.tag,
  });

  final String label;

  /// The everyday glyph, drawn on every unselected destination.
  final IconData icon;

  /// The filled variant, drawn on the selected one.
  ///
  /// Both shells use it now. The desktop sidebar used to stay on [icon] and
  /// carry selection with an accent bar against the leading edge alone, on the
  /// argument that swapping the glyph as well reads as two things happening at
  /// once. That argument was written when selection was a hairline; it is now a
  /// filled block in the accent, and against a solid field the outline glyph is
  /// the one thing that still looks unselected.
  final IconData selectedIcon;

  final int badgeCount;

  /// A short word set in a filled pill after the label — "New".
  ///
  /// Not a count and not a state: it is an introduction, and the sidebar drops
  /// it once the destination has actually been used. A badge that never goes
  /// away stops being an introduction and becomes decoration.
  final String? tag;

  NavDestination withBadge(int count) => NavDestination(
    label: label,
    icon: icon,
    selectedIcon: selectedIcon,
    tag: tag,
    badgeCount: count,
  );
}

/// A titled run of destinations in the desktop sidebar.
///
/// Grouping is what stops a sidebar reading as one undifferentiated list once
/// it passes about five entries: the eye lands on a heading, not on the sixth
/// row of identical text. A null [header] means the group opens with no label
/// above it, which is where the everyday destinations belong.
class NavGroup {
  const NavGroup({
    required this.destinations,
    this.header,
    this.pinned = false,
    this.ruled = false,
  });

  /// Passed to `UtilityLabel`, which does the uppercasing — so this is written
  /// in ordinary sentence case rather than as a SHOUTED literal.
  final String? header;

  final List<NavDestination> destinations;

  /// Pushed to the foot of the sidebar rather than following the group above
  /// it. Sync and Settings are things you go to occasionally and on purpose;
  /// putting them at the bottom keeps the top of the sidebar entirely about
  /// music, which is what you are here for.
  final bool pinned;

  /// Opens with a hairline instead of a heading.
  ///
  /// For a group that is genuinely separate from the one above it but has no
  /// name worth spending a line on — a single destination, in practice. A
  /// heading over one row reads as a category with one thing in it.
  final bool ruled;
}

/// Desktop navigation.
///
/// ```text
/// Home
/// Search
///
/// YOUR MUSIC
/// Songs
/// Albums
/// Artists
/// Libraries
/// ──────────
/// Sound engineer
///
/// …
/// Sync
/// Settings
/// ```
///
/// Search sits at the top beside Home rather than under the library heading:
/// it is a way *into* the music, not one of the shelves.
///
/// The sound engineer sits on its own between the shelves and the pinned pair,
/// with a rule above it rather than a heading — a heading over one row reads as
/// a category with one thing in it. It used to be deliberately absent, on the
/// argument that a sidebar listing every settings sub-page is what makes an
/// application read as an admin console. That still holds for settings; it does
/// not hold for this. It is not a settings sub-page — it is the one place in
/// the product where you change what the music *sounds like*, which is the best
/// thing the app does, and burying it three levels down was hiding it.
const desktopGroups = <NavGroup>[
  NavGroup(
    destinations: [
      NavDestination(
        label: 'Home',
        icon: Icons.home_outlined,
        selectedIcon: Icons.home_rounded,
      ),
      NavDestination(
        label: 'Search',
        icon: Icons.search_outlined,
        selectedIcon: Icons.search_rounded,
      ),
    ],
  ),
  NavGroup(
    header: 'Your music',
    destinations: [
      NavDestination(
        label: 'Songs',
        icon: Icons.music_note_outlined,
        selectedIcon: Icons.music_note_rounded,
      ),
      NavDestination(
        label: 'Albums',
        icon: Icons.album_outlined,
        selectedIcon: Icons.album_rounded,
      ),
      NavDestination(
        label: 'Artists',
        icon: Icons.person_outline_rounded,
        selectedIcon: Icons.person_rounded,
      ),
      // Last in the group rather than first: Songs, Albums and Artists are
      // ways of browsing the music, and this answers the adjacent but
      // different question of where it comes from — the same reason
      // `LibrariesScreen` moved out from the top of mobile's Explore tab
      // rather than staying above its shelves. It used to have no desktop
      // destination at all; the only way to it was mobile's Explore tab.
      NavDestination(
        label: 'Libraries',
        icon: Icons.dns_outlined,
        selectedIcon: Icons.dns_rounded,
      ),
    ],
  ),
  NavGroup(
    ruled: true,
    destinations: [
      NavDestination(
        label: 'Sound engineer',
        icon: Icons.graphic_eq_rounded,
        selectedIcon: Icons.graphic_eq_rounded,
        tag: 'New',
      ),
    ],
  ),
  NavGroup(
    pinned: true,
    destinations: [
      NavDestination(
        label: 'Sync',
        icon: Icons.sync_outlined,
        selectedIcon: Icons.sync_rounded,
      ),
      NavDestination(
        label: 'Settings',
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
      ),
    ],
  ),
];

/// The desktop destinations, by name.
///
/// Declared in the same order [desktopGroups] flattens to, and the desktop
/// shell relies on that: `ShellDestination.songs.index` *is* the index of the
/// songs page. Keeping the two together in one file is what makes that
/// coupling checkable by eye — split across two files it is the kind of thing
/// that silently goes wrong the first time a destination is inserted.
///
/// It exists so a page can send somebody to another destination by name rather
/// than by number — see `ShellNavigation.goToDestination`. Pushing is not an
/// option there: pushing Songs onto the content region's navigator would leave
/// the sidebar pointing at Home while the page said Songs, and pushing it onto
/// the root navigator would cover the sidebar and the transport strip along
/// with it. Changing destination is the shell's business, so the shell is
/// asked.
enum ShellDestination {
  home,
  search,
  songs,
  albums,
  artists,
  libraries,
  sound,
  sync,
  settings,
}

/// Every desktop destination in the order the sidebar presents them, which is
/// the order the content region's pages must be in.
final desktopDestinations = <NavDestination>[
  for (final group in desktopGroups) ...group.destinations,
];

/// Phone navigation: four tabs, because the phone is a music player first and a
/// sync client second.
///
/// ```text
/// Home   Library   Explore   Settings
/// ```
///
/// Each answers one question, and they are deliberately different questions:
/// what have I been listening to, what have I saved, and what can I reach right
/// now. The third used to be called Search, which named the control rather than
/// the place — searching is one thing you do in Explore, alongside seeing which
/// libraries are answering and browsing any of them.
///
/// Three of those are music and the fourth is not, which is the whole question
/// this list had to answer. Settings used to be a glyph in the corner of Home,
/// and a corner glyph is where you put a destination you would rather people
/// did not find — fine for an admin console, wrong for the screen that holds
/// the light/dark switch, the accent, the sound engineer and the pairing. Those
/// are the things somebody goes looking for on purpose, and the way you go
/// looking for something on a phone is along the bottom edge.
///
/// The desktop keeps Settings pinned at the foot of the sidebar rather than
/// beside Home for exactly the same reason read the other way round: a sidebar
/// has room to say "these are occasional" with position, and a four-tab bar
/// does not, so the phone spends a tab and the desktop spends a gap.
///
/// It is appended rather than inserted, and that ordering is load-bearing:
/// `ShellNavigation.homeTab`, `libraryTab` and `exploreTab` are index constants
/// other screens navigate by — the sync screen sends people to `libraryTab`
/// when a download finishes — and appending is what keeps all three pointing
/// where they always did. Inserting Settings anywhere else would compile,
/// change nothing visibly, and send that screen to the wrong tab.
const mobileDestinations = <NavDestination>[
  NavDestination(
    label: 'Home',
    icon: Icons.home_outlined,
    selectedIcon: Icons.home_rounded,
  ),
  NavDestination(
    label: 'Library',
    icon: Icons.library_music_outlined,
    selectedIcon: Icons.library_music_rounded,
  ),
  NavDestination(
    label: 'Explore',
    icon: Icons.explore_outlined,
    selectedIcon: Icons.explore_rounded,
  ),
  NavDestination(
    label: 'Settings',
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings_rounded,
  ),
];
