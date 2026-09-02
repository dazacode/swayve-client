import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/app_info.dart';
import '../../core/models/music_library.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/sound_controller.dart';
import '../../core/services/theme_controller.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../mobile/mobile_controller.dart';
import 'about_settings_screen.dart';
import 'appearance_settings_screen.dart';
import 'conversion_settings_screen.dart';
import 'diagnostics_screen.dart';
import 'library_settings_screen.dart';
import 'lookup_settings_screen.dart';
import 'lyrics_settings_screen.dart';
import 'plugins_settings_screen.dart';
import 'settings_kit.dart';
import 'sharing_settings_screen.dart';
import 'sound_settings_screen.dart';
import 'this_computer_settings_screen.dart';

/// The way in to every settings screen.
///
/// This used to be every setting, on one continuous scroll — a dozen sections
/// of toggles, meters and buttons with no hierarchy between "which colour" and
/// "forget this library". Now it is a menu: iOS gets the flat, hairline list
/// its own Settings app uses (`AdaptiveSettingsGroup`, in `settings_kit.dart`);
/// Android gets that same list grouped into rounded cards, the way the stock
/// Settings app and every OEM skin present a menu; the desktop gets neither —
/// it was never the mess this was fixing, and a `chrome://settings`-style
/// sidebar-and-pane suits the width it actually has. What each row leads to is
/// a screen of its own, reached the way this feature already sent people to
/// Sound and Downloads and Plugins before any of the rest of it moved.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, this.embedded = false});

  /// True when rendered inside the desktop shell, which supplies the chrome.
  ///
  /// Desktop only ever passes `true` here — the Settings destination is
  /// embedded directly into the shell's content region and never pushed — so
  /// the desktop branch below owns its own `AppPage` unconditionally rather
  /// than threading the flag through a mode it never takes.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final role = context.read<AppRole>();

    if (role.isDesktop) return const _DesktopSettingsBody();

    final page = AppPage(
      title: 'Settings',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      slivers: const [_MobileSettingsRoot()],
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }
}

// ---------------------------------------------------------------------------
// Mobile: a menu, grouped and reached by pushing — flat hairlines on iOS,
// rounded cards on Android, both from `AdaptiveSettingsGroup`.
// ---------------------------------------------------------------------------

/// The root menu, as a sliver.
///
/// It builds a sliver rather than a box because [AppPage] takes slivers now,
/// and because keeping it a widget — rather than inlining its `SettingsList`
/// into [SettingsScreen.build] — is what keeps the five controllers it watches
/// out of the page's own build. A rebuild when the plugin count changes should
/// not rebuild the navigation bar above it.
class _MobileSettingsRoot extends StatelessWidget {
  const _MobileSettingsRoot();

  /// A settings-topic badge colour: every row shares the same saturation and
  /// lightness, so only the hue tells one topic from another. The old seeds
  /// (violet at 65% saturation next to a neon orange next to two identical
  /// golds) each looked fine alone and clashed as a set; holding S and L
  /// still is what makes seven colours read as one coordinated row of icons
  /// instead of a scattered wheel. [AccentPalette.from] still does its own
  /// contrast walk on top of whatever comes out of this.
  static Color _topic(double hue) =>
      HSLColor.fromAHSL(1, hue, 0.55, 0.52).toColor();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final theme = context.watch<ThemeController>();
    final sound = context.watch<SoundController>();
    final library = context.watch<LibraryStore>();
    final pluginCount = context.watch<PluginManager>().installed.length;

    final themeLabel = switch (theme.mode) {
      ThemeMode.system => 'System',
      ThemeMode.dark => 'Dark',
      ThemeMode.light => 'Light',
    };

    final libraryValue = !mobile.isPaired
        ? LibraryWords.notConnected
        : mobile.devices.length > 1
        ? '${mobile.connectedCount} of ${mobile.devices.length}'
        : mobile.server!.name;

    return SettingsList.sliver(
      children: [
        AdaptiveSettingsGroup(
          rows: [
            SettingsNavRow(
              icon: Icons.smartphone_rounded,
              iconSeed: AppColors.accent,
              label: 'This phone',
              value: mobile.identity.name,
              onTap: () => AppNavigator.openThisPhone(context),
            ),
          ],
        ),
        AdaptiveSettingsGroup(
          rows: [
            SettingsNavRow(
              icon: Icons.palette_rounded,
              iconSeed: _topic(270),
              label: 'Appearance',
              value: themeLabel,
              onTap: () => AppNavigator.openAppearance(context),
            ),
            SettingsNavRow(
              icon: Icons.graphic_eq_rounded,
              iconSeed: _topic(160),
              label: 'Sound & Playback',
              value: sound.route.name,
              onTap: () => AppNavigator.openSound(context),
            ),
            SettingsNavRow(
              icon: Icons.extension_rounded,
              iconSeed: _topic(25),
              label: 'Plugins',
              value: pluginCount == 0
                  ? 'None installed'
                  : '$pluginCount installed',
              onTap: () => AppNavigator.openPlugins(context),
            ),
            SettingsNavRow(
              icon: Icons.lyrics_rounded,
              iconSeed: _topic(85),
              label: 'Lyrics & Annotations',
              onTap: () => AppNavigator.openLyricsSettings(context),
            ),
            // Here on the phone as well as in the desktop sidebar, which is
            // new. Two of the three switches behind it govern lookups only
            // the computer performs — a phone opening this page sees them
            // and they do nothing here — and that is still the better of the
            // two available wrongs: the third one gates a lookup this device
            // really does perform, on the artist page, and hiding the row
            // would leave it ungrantable and unwithdrawable on the very
            // device doing it.
            SettingsNavRow(
              icon: Icons.travel_explore_rounded,
              iconSeed: _topic(215),
              label: 'Looking things up',
              onTap: () => AppNavigator.openLookupSettings(context),
            ),
          ],
        ),
        AdaptiveSettingsGroup(
          rows: [
            SettingsNavRow(
              icon: Icons.sd_storage_rounded,
              iconSeed: _topic(50),
              label: 'Storage & Downloads',
              value: formatBytes(library.storageUsedBytes),
              onTap: () => AppNavigator.openDownloads(context),
            ),
            SettingsNavRow(
              icon: Icons.sync_rounded,
              iconSeed: _topic(190),
              label: 'Library & Sync',
              value: libraryValue,
              onTap: () => AppNavigator.openLibrarySync(context),
            ),
          ],
        ),
        // Its own group, under its own heading, and both of those are the
        // point. A diagnostics page filed under About would be a technical
        // curiosity somebody finds by accident; filed under **Beta** it is a
        // label that says what this build is and why the row exists — which is
        // the one thing a tester needs to understand without being told.
        //
        // The heading also carries an expiry date of a kind. When the app
        // stops being a beta this group is what comes out, and having it stand
        // apart means removing it is deleting a block rather than unpicking a
        // row from the middle of a list somebody has learned the shape of.
        AdaptiveSettingsGroup(
          header: 'Beta',
          rows: [
            SettingsNavRow(
              icon: Icons.monitor_heart_rounded,
              iconSeed: _topic(305),
              label: 'Diagnostics',
              // The build, not a count or a state. Somebody reporting a
              // problem is going to be asked "which build?" and this is the
              // row that answers it before they have even opened the screen.
              value: '$kAppVersion ($kBuildNumber)',
              onTap: () => AppNavigator.openDiagnostics(context),
            ),
          ],
        ),
        AdaptiveSettingsGroup(
          rows: [
            SettingsNavRow(
              icon: Icons.info_rounded,
              iconSeed: _topic(350),
              label: 'About',
              value: kAppVersion,
              onTap: () => AppNavigator.openAbout(context),
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Desktop: a `chrome://settings`-style sidebar and pane, confined to the
// content region the shell already gives the Settings destination. The outer
// eight-item shell sidebar is untouched — this is a second, narrower one that
// only exists while Settings is open.
// ---------------------------------------------------------------------------

/// One entry in the desktop category list: what it's called, what marks it,
/// and the content it shows once selected.
class _DesktopCategory {
  const _DesktopCategory({
    required this.label,
    required this.icon,
    required this.builder,
  });

  final String label;
  final IconData icon;
  final WidgetBuilder builder;
}

class _DesktopSettingsBody extends StatefulWidget {
  const _DesktopSettingsBody();

  @override
  State<_DesktopSettingsBody> createState() => _DesktopSettingsBodyState();
}

class _DesktopSettingsBodyState extends State<_DesktopSettingsBody> {
  static const _sidebarWidth = 232.0;

  static final _groups = <List<_DesktopCategory>>[
    [
      _DesktopCategory(
        label: 'This computer',
        icon: Icons.computer_rounded,
        builder: (_) => const ThisComputerSettingsScreen(),
      ),
    ],
    [
      _DesktopCategory(
        label: 'Appearance',
        icon: Icons.palette_rounded,
        builder: (_) => const AppearanceSettingsScreen(embedded: true),
      ),
      _DesktopCategory(
        label: 'Sound & Playback',
        icon: Icons.graphic_eq_rounded,
        builder: (_) => const SoundSettingsScreen(embedded: true),
      ),
      _DesktopCategory(
        label: 'Plugins',
        icon: Icons.extension_rounded,
        builder: (_) => const PluginsSettingsScreen(embedded: true),
      ),
    ],
    [
      _DesktopCategory(
        label: 'Your library',
        icon: Icons.library_music_rounded,
        builder: (_) => const YourLibrarySettingsScreen(),
      ),
      _DesktopCategory(
        label: 'Sharing',
        icon: Icons.wifi_tethering_rounded,
        builder: (_) => const SharingSettingsScreen(),
      ),
      _DesktopCategory(
        label: 'Looking things up',
        icon: Icons.travel_explore_rounded,
        builder: (_) => const LookupSettingsScreen(embedded: true),
      ),
      _DesktopCategory(
        label: 'Lyrics & Annotations',
        icon: Icons.lyrics_rounded,
        builder: (_) => const LyricsSettingsScreen(embedded: true),
      ),
      _DesktopCategory(
        label: 'Converting for phones',
        icon: Icons.autorenew_rounded,
        builder: (_) => const ConversionSettingsScreen(),
      ),
    ],
    [
      // Last group on the computer as well, and beside About rather than in a
      // group of its own: the desktop sidebar already separates its groups
      // with space, so a one-row group here would read as a gap for the sake
      // of a gap. The phone's version carries a "Beta" heading because a flat
      // list has no other way to say it.
      _DesktopCategory(
        label: 'Diagnostics',
        icon: Icons.monitor_heart_rounded,
        builder: (_) => const DiagnosticsScreen(embedded: true),
      ),
      _DesktopCategory(
        label: 'About',
        icon: Icons.info_rounded,
        builder: (_) => const AboutSettingsScreen(embedded: true),
      ),
    ],
  ];

  int _selected = 0;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final flat = <_DesktopCategory>[for (final group in _groups) ...group];
    final current = flat[_selected];

    final sidebarChildren = <Widget>[];
    var index = 0;
    for (var g = 0; g < _groups.length; g++) {
      if (g > 0) sidebarChildren.add(const SizedBox(height: AppSpace.md));
      for (final category in _groups[g]) {
        final rowIndex = index;
        sidebarChildren.add(
          _DesktopCategoryRow(
            label: category.label,
            icon: category.icon,
            selected: rowIndex == _selected,
            onTap: () => setState(() => _selected = rowIndex),
          ),
        );
        index++;
      }
    }

    // [AppPage.fill] rather than slivers: the body is two panes side by side,
    // not a list. The right-hand pane builds a whole `AppPage` of its own — one
    // per category — so this is a page nested inside a page, which is exactly
    // what `fill` is for and why the outer title here does not collapse.
    return AppPage.fill(
      title: 'Settings',
      padBody: false,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _sidebarWidth,
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.xs,
                vertical: AppSpace.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: sidebarChildren,
              ),
            ),
          ),
          VerticalDivider(width: 1, color: music.divider),
          Expanded(child: current.builder(context)),
        ],
      ),
    );
  }
}

/// One row of the desktop category list. Modelled directly on the outer shell
/// sidebar's own `_NavItem` (`app/shell/desktop_sidebar.dart`) — same row
/// height, same selected-pill radius and colours, same hover wash — so the
/// settings pane reads as a smaller sibling of the shell's own navigation
/// rather than a different visual language nested inside it.
class _DesktopCategoryRow extends StatefulWidget {
  const _DesktopCategoryRow({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_DesktopCategoryRow> createState() => _DesktopCategoryRowState();
}

class _DesktopCategoryRowState extends State<_DesktopCategoryRow> {
  static const _rowHeight = 40.0;

  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final selected = widget.selected;

    final foreground = selected
        ? music.onAccentField
        : _hovered
        ? music.textPrimary
        : music.textSecondary;

    return Semantics(
      button: true,
      selected: selected,
      label: widget.label,
      onTap: widget.onTap,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 1),
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.fast),
              curve: AppMotion.curve,
              height: _rowHeight,
              decoration: BoxDecoration(
                color: selected
                    ? music.accentField
                    : _hovered
                    ? music.surfaceRaised
                    : const Color(0x00000000),
                borderRadius: AppRadii.allSmall,
              ),
              child: Row(
                children: [
                  const SizedBox(width: AppSpace.sm),
                  Icon(widget.icon, size: 20, color: foreground),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(
                    child: Text(
                      widget.label,
                      style: AppType.body.copyWith(
                        color: foreground,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
