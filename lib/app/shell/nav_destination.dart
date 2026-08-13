import 'package:flutter/material.dart';

/// One entry in the desktop sidebar or the mobile tab bar.
class NavDestination {
  const NavDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    this.badgeCount = 0,
  });

  final String label;

  /// The everyday glyph. The desktop sidebar uses only this one: selection is
  /// carried there by an accent indicator and a tinted icon, and swapping the
  /// glyph as well reads as two things happening at once.
  final IconData icon;

  /// The filled variant, used by the phone's tab bar where there is no
  /// indicator bar to carry the selected state.
  final IconData selectedIcon;

  final int badgeCount;

  NavDestination withBadge(int count) => NavDestination(
        label: label,
        icon: icon,
        selectedIcon: selectedIcon,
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
///
/// …
/// Sync
/// Settings
/// ```
///
/// Search sits at the top beside Home rather than under the library heading:
/// it is a way *into* the music, not one of the shelves. Sound settings are
/// deliberately absent — they are one card inside Settings, and a sidebar that
/// lists every settings sub-page is what makes an application read as an admin
/// console.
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

/// Every desktop destination in the order the sidebar presents them, which is
/// the order the content region's pages must be in.
final desktopDestinations = <NavDestination>[
  for (final group in desktopGroups) ...group.destinations,
];

/// Phone navigation: three tabs, because the phone is a music player first and
/// a sync client second.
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
    label: 'Search',
    icon: Icons.search_outlined,
    selectedIcon: Icons.search_rounded,
  ),
];
