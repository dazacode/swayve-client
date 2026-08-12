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
  final IconData icon;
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
/// row of identical text. A null [header] means the group opens the pane with
/// no label above it, which is where the everyday destinations belong.
class NavGroup {
  const NavGroup({required this.destinations, this.header});

  final String? header;
  final List<NavDestination> destinations;
}

/// Desktop navigation: the computer is a library manager, so the sync surface
/// is a first-class destination.
const desktopGroups = <NavGroup>[
  NavGroup(
    destinations: [
      NavDestination(
        label: 'Home',
        icon: Icons.home_outlined,
        selectedIcon: Icons.home_rounded,
      ),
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
      NavDestination(
        label: 'Search',
        icon: Icons.search_outlined,
        selectedIcon: Icons.search_rounded,
      ),
    ],
  ),
  NavGroup(
    header: 'SYNC',
    destinations: [
      NavDestination(
        label: 'Sync',
        icon: Icons.sync_outlined,
        selectedIcon: Icons.sync_rounded,
      ),
    ],
  ),
  NavGroup(
    header: 'SETTINGS',
    destinations: [
      NavDestination(
        label: 'Sound',
        icon: Icons.graphic_eq_outlined,
        selectedIcon: Icons.graphic_eq_rounded,
      ),
      NavDestination(
        label: 'Settings',
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings_rounded,
      ),
    ],
  ),
];

/// Every desktop destination in the order the pane presents them, which is the
/// order the content pane's pages must be in.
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
