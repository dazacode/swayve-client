import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../core/app_info.dart';
import '../../core/services/accent_controller.dart';
import '../../core/database/app_database.dart';
import '../../core/networking/protocol.dart';
import '../../core/plugins/plugin_manager.dart';
import '../../core/services/app_role.dart';
import '../../core/services/device_identity.dart';
import '../../core/services/library_store.dart';
import '../../core/services/player_controller.dart';
import '../../core/services/sound_controller.dart';
import '../../core/services/sync_activity.dart';
import '../../core/services/theme_controller.dart';
import '../../core/services/update_checker.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide EmptyState, SectionHeader;
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../../mobile/mobile_controller.dart';
// For [confirmRemoveDownloads] — the app's one removal confirmation, which
// lives beside the song list because that is where the other three callers of
// it are.
import '../library/track_list_view.dart';
import '../setup/setup_screen.dart';

// ---------------------------------------------------------------------------
// The settings kit.
//
// Settings is the product in utility mode: dense, scannable, quiet. There is no
// hero type on these screens and no card around anything — a section is a
// utility label followed by rows sitting directly on the canvas, separated by a
// hairline and a gap (§7).
//
// The widgets below are the whole vocabulary those screens are built from, and
// they live here rather than in three copies because the audit found three
// near-identical chips and two near-identical option rows scattered across the
// feature. `sound_settings_screen.dart` and `download_settings_screen.dart`
// import them from here. They are deliberately not public API: nothing outside
// `features/settings` should reach for them until they have earned a place in
// `lib/design/components`, at which point sync's copies can go too.
// ---------------------------------------------------------------------------

/// A run of settings: a utility header, then rows on the canvas.
///
/// Rows given as [rows] are separated by a hairline. Anything that is not a
/// row — a meter, a paragraph, a group of buttons, an Advanced disclosure —
/// goes in [header] or [footer], where it gets space instead of a rule.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    required this.title,
    this.rows = const <Widget>[],
    this.count,
    this.actionLabel,
    this.onAction,
    this.header,
    this.footer,
    super.key,
  });

  final String title;

  /// The rows of the section, separated by a hairline.
  final List<Widget> rows;

  final int? count;
  final String? actionLabel;
  final VoidCallback? onAction;

  /// Sits between the header and the rows — a storage meter, for instance.
  final Widget? header;

  /// Sits under the rows: explanation, actions, Advanced.
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(
            title: title,
            count: count,
            actionLabel: actionLabel,
            onAction: onAction,
            expressive: false,
          ),
          if (header != null) ...[
            const SizedBox(height: AppSpace.md),
            header!,
          ],
          if (rows.isNotEmpty) ...[
            const SizedBox(height: AppSpace.xs),
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const Divider(),
              rows[i],
            ],
          ],
          if (footer != null) ...[
            const SizedBox(height: AppSpace.md),
            footer!,
          ],
        ],
      ),
    );
  }
}

/// One line of a section: what it is on the left, what it says on the right.
///
/// Technical values — sizes, rates, formats, ports, paths — pass [mono], which
/// is the whole reason the secondary face exists.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    required this.label,
    this.value,
    this.subtitle,
    this.mono = false,
    this.valueColor,
    this.trailing,
    this.onTap,
    this.chevron,
    super.key,
  });

  final String label;
  final String? value;
  final String? subtitle;

  /// Sets [value] in the technical voice.
  final bool mono;

  /// Overrides the colour of [value] — a limit that has been exceeded goes
  /// negative, a folder nobody has chosen goes disabled.
  ///
  /// Null means "the ordinary value colour", which is resolved in [build]
  /// rather than defaulted here: the ordinary value colour is the ground's
  /// secondary ink, and a ground is not a constant a field initialiser can
  /// hold.
  final Color? valueColor;

  /// A [StatusLabel], a [QualityBadge] — something the value can't be said in.
  final Widget? trailing;

  /// Present when the row goes somewhere, which is what puts a chevron on it.
  final VoidCallback? onTap;

  /// Overrides the chevron, for a tappable row that isn't navigational.
  final bool? chevron;

  @override
  Widget build(BuildContext context) {
    final showChevron = chevron ?? (onTap != null);
    final music = context.music;

    final row = Container(
      constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: AppType.body),
                if (subtitle != null) ...[
                  const SizedBox(height: AppSpace.xxs),
                  Text(
                    subtitle!,
                    style: AppType.metadata.copyWith(color: music.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          if (value != null) ...[
            const SizedBox(width: AppSpace.md),
            Flexible(
              child: Text(
                value!,
                style: (mono ? AppType.monoSmall : AppType.metadata)
                    .copyWith(color: valueColor ?? music.textSecondary),
                textAlign: TextAlign.end,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
          if (trailing != null) ...[
            const SizedBox(width: AppSpace.md),
            trailing!,
          ],
          if (showChevron) ...[
            const SizedBox(width: AppSpace.xs),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: music.textDisabled,
            ),
          ],
        ],
      ),
    );

    if (onTap == null) return row;
    return _Pressable(onTap: onTap!, child: row);
  }
}

/// A settings row whose control is a switch.
///
/// Wraps [AdaptiveSwitchRow] rather than replacing it: which switch is drawn is
/// platform behaviour, and Apple's capsule on iOS against Material's track
/// everywhere else is deliberate. All this adds is the row's own metrics, so a
/// switch line and a value line are the same height.
class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    super.key,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
      padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
      child: AdaptiveSwitchRow(
        title: title,
        subtitle: subtitle,
        value: value,
        onChanged: onChanged,
      ),
    );
  }
}

/// One choice out of several, with a radio mark.
///
/// The single option row for the whole feature. It replaces `_ProfileOption`,
/// and `_ProfileRow` in `features/sync/sync_setup_sheet.dart` is the same widget
/// again and should be folded into this one.
class SettingsOptionRow extends StatelessWidget {
  const SettingsOptionRow({
    required this.title,
    required this.selected,
    required this.onTap,
    this.value,
    this.summary,
    this.note,
    super.key,
  });

  final String title;
  final bool selected;
  final VoidCallback onTap;

  /// The number that makes the choice — a projected size. Set in the technical
  /// voice, and picked out in the accent on the option in force.
  final String? value;

  final String? summary;

  /// A consequence worth spelling out before the choice is made.
  final String? note;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    return _Pressable(
      onTap: onTap,
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 20,
                color: selected ? music.accent : music.textDisabled,
              ),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(title, style: AppType.body)),
                      if (value != null) ...[
                        const SizedBox(width: AppSpace.md),
                        Text(
                          value!,
                          style: AppType.monoSmall.copyWith(
                            color: selected
                                ? music.accent
                                : music.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (summary != null) ...[
                    const SizedBox(height: AppSpace.xxs),
                    Text(
                      summary!,
                      style:
                          AppType.metadata.copyWith(color: music.textSecondary),
                    ),
                  ],
                  if (note != null) ...[
                    const SizedBox(height: AppSpace.xs),
                    Text(
                      note!,
                      style:
                          AppType.caption.copyWith(color: music.textDisabled),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A selectable chip.
///
/// The one chip for the whole feature, replacing `_BudgetChip` and
/// `_PresetChip`; `_LimitChip` in `features/sync/sync_setup_sheet.dart` is the
/// third copy and should be folded into this one.
///
/// A pill, and one of the few places the shape is allowed to be one: §8 lists a
/// selected filter chip as a case where the capsule carries meaning rather than
/// decorating a rectangle.
class SettingsChip extends StatelessWidget {
  const SettingsChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.enabled = true,
    this.mono = false,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool enabled;

  /// True when the label is a measurement — `8 GB` — rather than a name.
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final color = selected ? music.accent : music.textSecondary;

    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: MouseRegion(
          cursor:
              enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          child: GestureDetector(
            onTap: enabled ? onTap : null,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.instant),
              curve: AppMotion.curve,
              constraints: const BoxConstraints(minHeight: AppSpace.xl),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.md,
                vertical: AppSpace.xs,
              ),
              decoration: BoxDecoration(
                color: selected ? music.accentWash : Colors.transparent,
                borderRadius: AppRadii.allPill,
                border: Border.all(
                  color: selected ? music.accent : music.divider,
                ),
              ),
              child: Text(
                label,
                style: (mono ? AppType.monoSmall : AppType.metadata)
                    .copyWith(color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The Advanced disclosure (§46).
///
/// Bundle identifiers, protocol numbers, encoder banners, absolute paths and
/// network addresses are all real and all reachable — they are simply not the
/// default view of a settings screen. Collapsed by default, one tap away, and
/// the only place in the product where a port number is allowed on screen.
class SettingsAdvanced extends StatefulWidget {
  const SettingsAdvanced({required this.rows, this.label = 'Advanced', super.key});

  /// The diagnostics, as ordinary rows.
  final List<Widget> rows;

  final String label;

  @override
  State<SettingsAdvanced> createState() => _SettingsAdvancedState();
}

class _SettingsAdvancedState extends State<SettingsAdvanced> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Pressable(
          onTap: () => setState(() => _open = !_open),
          child: Container(
            constraints:
                const BoxConstraints(minHeight: AppSizes.minTouchTarget),
            padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
            child: Row(
              children: [
                Expanded(child: UtilityLabel(widget.label)),
                AnimatedRotation(
                  turns: _open ? 0.25 : 0,
                  duration: AppMotion.of(context, AppMotion.fast),
                  curve: AppMotion.curve,
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: context.music.textDisabled,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: AppMotion.of(context, AppMotion.fast),
          curve: AppMotion.curve,
          alignment: Alignment.topCenter,
          child: _open
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < widget.rows.length; i++) ...[
                      if (i > 0) const Divider(),
                      widget.rows[i],
                    ],
                  ],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// A quiet line of explanation under a section.
class SettingsNote extends StatelessWidget {
  const SettingsNote(this.text, {this.quiet = false, this.color, super.key});

  final String text;

  /// Caption size rather than metadata: for the second sentence of an
  /// explanation, not for anything that has to be read.
  final bool quiet;

  /// Overrides the ink, for the handful of notes that report a problem rather
  /// than explain a setting — "over the limit" is set in [MusicTheme.negative].
  ///
  /// Null rather than a defaulted colour, because the default is a fact about
  /// the ground: a note is secondary ink, or disabled ink when it is [quiet],
  /// and neither is a constant a field initialiser can name. It is resolved in
  /// [build] instead.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    return Text(
      text,
      style: (quiet ? AppType.caption : AppType.metadata).copyWith(
        color: color ?? (quiet ? music.textDisabled : music.textSecondary),
      ),
    );
  }
}

/// How loudly an action should ask to be pressed.
enum SettingsActionTone { primary, secondary, quiet, danger }

/// A button in a settings section.
///
/// Built on the themed Material buttons rather than on the old `AppButton`,
/// which draws a pill with an accent glow behind it — a shadow the design
/// system does not have (§6) and a shape it reserves for meaning (§8).
class SettingsAction extends StatelessWidget {
  const SettingsAction({
    required this.label,
    this.onPressed,
    this.tone = SettingsActionTone.secondary,
    this.busy = false,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final SettingsActionTone tone;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    final action = enabled ? onPressed : null;
    final disabledInk = context.music.textDisabled;
    final dangerInk = context.music.negative;

    final style = ButtonStyle(
      textStyle: WidgetStatePropertyAll(
        AppType.body.copyWith(fontWeight: FontWeight.w600),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.xs),
      ),
      minimumSize: const WidgetStatePropertyAll(
        Size(0, AppSizes.minTouchTarget),
      ),
    );

    final child = busy
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AdaptiveSpinner(size: 14, color: context.music.textSecondary),
              const SizedBox(width: AppSpace.xs),
              Text(label),
            ],
          )
        : Text(label);

    return switch (tone) {
      SettingsActionTone.primary =>
        FilledButton(onPressed: action, style: style, child: child),
      SettingsActionTone.secondary =>
        OutlinedButton(onPressed: action, style: style, child: child),
      SettingsActionTone.quiet =>
        TextButton(onPressed: action, style: style, child: child),
      SettingsActionTone.danger => TextButton(
          onPressed: action,
          style: style.copyWith(
            // Both colours are read here rather than inside the resolver: a
            // `WidgetStateProperty` outlives the build that made it, and a
            // closure that reaches for a theme through a captured
            // `BuildContext` is one that can be asked after its element has
            // gone.
            foregroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.disabled)
                  ? disabledInk
                  : dangerInk,
            ),
          ),
          child: child,
        ),
    };
  }
}

/// A group of buttons that wraps rather than overflows.
class SettingsActions extends StatelessWidget {
  const SettingsActions(this.children, {super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpace.sm,
      runSpacing: AppSpace.xs,
      children: children,
    );
  }
}

/// Hover and press feedback for a row, without needing a `Material` above it.
///
/// `InkWell` would be the obvious choice and is the wrong one here: the desktop
/// shell renders these screens embedded, outside a `Scaffold`, and an ink
/// response with no `Material` ancestor throws.
class _Pressable extends StatefulWidget {
  const _Pressable({
    required this.onTap,
    required this.child,
    this.selected = false,
  });

  final VoidCallback onTap;
  final Widget child;
  final bool selected;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: Semantics(
          button: true,
          selected: widget.selected ? true : null,
          child: AnimatedContainer(
            duration: AppMotion.of(context, AppMotion.instant),
            curve: AppMotion.curve,
            color: _pressed
                ? context.music.pressOverlay
                : _hovered
                    ? context.music.hoverOverlay
                    : Colors.transparent,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The screen.
// ---------------------------------------------------------------------------

/// Settings for whichever half of the product is running.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, this.embedded = false});

  /// True when rendered inside the desktop shell, which supplies the chrome.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final role = context.read<AppRole>();

    final page = AppPage(
      title: 'Settings',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      body: SettingsList(
        children: [
          if (role.isDesktop)
            const _DesktopSettings()
          else
            const _MobileSettings(),
          const _AppearanceSection(),
          const _ColourSection(),
          const _SoundSection(),
          const _CrossfadeSection(),
          const _PluginsSection(),
          const _AboutSection(),
        ],
      ),
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }
}

/// The scroll view every settings screen uses.
///
/// A column of sections rather than a lazy list, which §11 allows: these are a
/// dozen fixed rows, not a library. The width is capped because a label at one
/// end of a 3000px window and its value at the other is not a row anybody can
/// read across.
class SettingsList extends StatelessWidget {
  const SettingsList({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: EdgeInsets.only(
        bottom: AppSpace.xxl + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints:
                const BoxConstraints(maxWidth: AppSizes.maxProseWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );
  }
}

// ------------------------------------------------------------------ desktop

class _DesktopSettings extends StatelessWidget {
  const _DesktopSettings();

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final library = context.watch<LibraryStore>();
    final folder = desktop.musicFolder;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          title: 'Your library',
          rows: [
            SettingsRow(
              label: 'Kept in',
              value: folder == null ? 'Not set up yet' : _shortPath(folder),
              mono: folder != null,
              valueColor: folder == null ? context.music.textDisabled : null,
            ),
            SettingsRow(
              label: 'Songs indexed',
              value: pluralize(library.trackCount, 'song'),
            ),
            const SettingsRow(
              label: 'Formats',
              value: 'MP3, M4A, AAC, FLAC, WAV',
              mono: true,
            ),
          ],
          footer: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsNote(
                desktop.hasFolder
                    // Said plainly because it is the deal this folder makes:
                    // one place, which is what lets everything downstream —
                    // cleaning, tagging, syncing — work on a whole library
                    // rather than on whichever corner of it was pointed at.
                    ? 'Swayve keeps your whole library in this one folder. '
                        'Music from anywhere else is brought into it.'
                    : 'Swayve can look around this computer and bring your '
                        'music together into one folder.',
              ),
              const SizedBox(height: AppSpace.md),
              SettingsActions([
                SettingsAction(
                  label: desktop.hasFolder
                      ? 'Find more music'
                      : 'Set up my library',
                  tone: SettingsActionTone.primary,
                  onPressed: () => unawaited(openSetup(context)),
                ),
                if (desktop.hasFolder) ...[
                  SettingsAction(
                    label: 'Change folder',
                    onPressed: desktop.chooseFolder,
                  ),
                  SettingsAction(
                    label: 'Rescan now',
                    busy: desktop.isScanning,
                    onPressed: desktop.isScanning ? null : desktop.rescan,
                  ),
                  SettingsAction(
                    label: 'Rebuild library',
                    tone: SettingsActionTone.quiet,
                    onPressed: desktop.isScanning
                        ? null
                        : () => desktop.rescan(force: true),
                  ),
                  SettingsAction(
                    label: 'Forget',
                    tone: SettingsActionTone.danger,
                    onPressed: () => _confirmForget(context, desktop),
                  ),
                ],
              ]),
              if (folder != null)
                SettingsAdvanced(
                  rows: [
                    SettingsRow(label: 'Full path', value: folder, mono: true),
                  ],
                ),
            ],
          ),
        ),
        _DeviceNameSection(
          title: 'This computer',
          hint: 'Shown on your phone when pairing',
          example: 'My PC',
          name: desktop.identity.name,
          onRename: desktop.rename,
        ),
        const _SharingSection(),
        const _LookupSection(),
        const _ConversionSection(),
      ],
    );
  }

  Future<void> _confirmForget(
    BuildContext context,
    DesktopController desktop,
  ) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Forget this folder?',
      message: 'The library index is cleared. Your music files are not touched.',
      confirmLabel: 'Forget',
      isDestructive: true,
    );
    if (confirmed) desktop.forgetFolder();
  }
}

/// The last two segments of a path.
///
/// The whole thing is a diagnostic — it belongs under Advanced with the ports
/// and the identifiers (§46) — but the folder somebody chose is still the
/// subject of the section, and `Music` on its own would not tell two of them
/// apart. The tail names it; the full path is one tap away.
String _shortPath(String path) {
  final parts = path
      .split(RegExp(r'[\\/]+'))
      .where((segment) => segment.isNotEmpty)
      .toList();
  if (parts.length <= 2) return path;
  return '…/${parts[parts.length - 2]}/${parts.last}';
}

/// Whether phones can reach this computer, and — under Advanced — where.
class _SharingSection extends StatelessWidget {
  const _SharingSection();

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final running = desktop.isServerRunning;

    return SettingsSection(
      title: 'Sharing',
      rows: [
        SettingsRow(
          label: 'Sharing with your phones',
          trailing: StatusLabel(
            running ? 'On' : 'Off',
            tone: running ? StatusTone.active : StatusTone.neutral,
          ),
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsNote(
            running
                ? 'Your phones can find this computer while the app is open.'
                : 'Phones cannot reach this computer until sharing is on.',
          ),
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: running ? 'Stop sharing' : 'Start sharing',
              onPressed: running ? desktop.stopServer : desktop.startServer,
            ),
          ]),
          SettingsAdvanced(
            rows: [
              SettingsRow(
                label: 'Port',
                value: '${desktop.serverPort ?? '—'}',
                mono: true,
              ),
              SettingsRow(
                label: 'Addresses',
                value: desktop.addresses.isEmpty
                    ? 'None detected'
                    : desktop.addresses.join(', '),
                mono: desktop.addresses.isNotEmpty,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// What the computer can do for a phone that has less room than it does.
///
/// Its job is to answer one question honestly: is there an encoder here or
/// not. When there isn't, the app still works — phones receive files exactly as
/// stored — and this section says so plainly rather than leaving someone to
/// wonder why a quality setting on their phone appears to do nothing.
/// The two places this app will reach out to about your music, and the
/// switches that stop it.
///
/// Both were previously reachable only through the dialog that asks for them
/// the first time — which meant they could be turned on and never turned off
/// again, from anywhere. A consent you cannot withdraw is not a consent, and
/// the switch that grants it should live where somebody would go looking for
/// it rather than behind the feature that happens to need it.
///
/// Two switches rather than one, deliberately, and the same reasoning the
/// setting keys already carry: these are different organisations receiving
/// different words. Agreeing to send an album title to MusicBrainz is not
/// agreeing to send an artist's name to Wikipedia.
class _LookupSection extends StatefulWidget {
  const _LookupSection();

  @override
  State<_LookupSection> createState() => _LookupSectionState();
}

class _LookupSectionState extends State<_LookupSection> {
  @override
  Widget build(BuildContext context) {
    final db = context.read<AppDatabase>();

    void set(String key, bool value) =>
        setState(() => db.setBoolSetting(key, value));

    return SettingsSection(
      title: 'Looking things up',
      rows: [
        SettingsSwitchRow(
          title: 'Album and track details',
          subtitle: 'Sends an album and artist name to MusicBrainz, the open '
              'music encyclopaedia, to fill in titles, track numbers and '
              'years. Nothing is changed without you seeing it first.',
          value: db.getBoolSetting(SettingKeys.metadataLookup),
          onChanged: (value) => set(SettingKeys.metadataLookup, value),
        ),
        SettingsSwitchRow(
          title: 'Artist biographies and pictures',
          subtitle: 'Sends an artist name to Wikipedia and Wikimedia Commons. '
              'What comes back is stored on this computer so it still reads '
              'with no connection, and it keeps its credit and licence.',
          value: db.getBoolSetting(SettingKeys.artistLookup),
          onChanged: (value) => set(SettingKeys.artistLookup, value),
        ),
      ],
      footer: const SettingsNote(
        'Both are off until you ask for them, both are asked for one album or '
        'one artist at a time, and neither sends anything about you — only the '
        'name of the thing being looked up. Your files never leave this '
        'computer.',
      ),
    );
  }
}

class _ConversionSection extends StatefulWidget {
  const _ConversionSection();

  @override
  State<_ConversionSection> createState() => _ConversionSectionState();
}

class _ConversionSectionState extends State<_ConversionSection> {
  int? _cacheBytes;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  Future<void> _measure() async {
    final desktop = context.read<DesktopController>();
    final size = await desktop.transcoder.cacheSizeBytes();
    if (!mounted) return;
    setState(() => _cacheBytes = size);
  }

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final transcoder = desktop.transcoder;
    final available = transcoder.isAvailable;
    final encoderPath = transcoder.lookup.encoder?.path;

    return SettingsSection(
      title: 'Converting for phones',
      rows: [
        SettingsRow(
          label: 'Encoder',
          trailing: StatusLabel(
            available ? 'Ready' : 'Not available',
            tone: available ? StatusTone.positive : StatusTone.caution,
          ),
        ),
        if (available) ...[
          SettingsRow(
            label: 'Converted copies held',
            value: _cacheBytes == null ? '—' : formatBytes(_cacheBytes!),
            mono: _cacheBytes != null,
          ),
          SettingsRow(
            label: 'Converting now',
            value: transcoder.isConverting
                ? pluralize(transcoder.activeConversions, 'song')
                : 'Nothing',
          ),
        ],
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'A phone can ask for smaller copies. This computer makes them, '
            'once, and keeps them for next time.',
          ),
          // When there is no encoder the message is a sentence worth reading;
          // when there is one it is an ffmpeg banner, which is a diagnostic and
          // lives under Advanced with the rest of them.
          if (!available) ...[
            const SizedBox(height: AppSpace.xs),
            SettingsNote(transcoder.lookup.message),
          ],
          if (available) ...[
            const SizedBox(height: AppSpace.md),
            SettingsActions([
              SettingsAction(
                label: 'Clear converted copies',
                busy: _clearing,
                onPressed: _clearing ? null : _clear,
              ),
            ]),
            const SizedBox(height: AppSpace.xs),
            const SettingsNote(
              'They rebuild themselves the next time a phone asks, so this '
              'costs time and nothing else.',
              quiet: true,
            ),
          ],
          SettingsAdvanced(
            rows: [
              SettingsRow(
                label: 'Encoder report',
                value: transcoder.lookup.message,
                mono: true,
              ),
              if (encoderPath != null)
                SettingsRow(
                  label: 'Encoder path',
                  value: encoderPath,
                  mono: true,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _clear() async {
    setState(() => _clearing = true);
    final freed = await context.read<DesktopController>().clearTranscodeCache();
    if (!mounted) return;
    setState(() {
      _clearing = false;
      _cacheBytes = 0;
    });
    showAppMessage(context, '${formatBytes(freed)} freed.');
  }
}

// ------------------------------------------------------------------- mobile

class _MobileSettings extends StatelessWidget {
  const _MobileSettings();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();
    final storage = mobile.storage;
    final budget = storage.budget;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DeviceNameSection(
          title: 'This phone',
          hint: 'What your libraries list this phone as',
          example: 'My iPhone',
          name: mobile.identity.name,
          onRename: mobile.rename,
        ),
        SettingsSection(
          title: 'Storage',
          rows: [
            SettingsRow(
              label: 'Downloaded songs',
              value: pluralize(library.downloadedCount, 'song'),
            ),
            SettingsRow(
              label: 'Space used',
              value: formatBytes(library.storageUsedBytes),
              mono: true,
            ),
            if (budget != null)
              SettingsRow(
                label: 'Limit',
                value: formatBytes(budget),
                mono: true,
                valueColor:
                    storage.isOverBudget ? context.music.negative : null,
              ),
            SettingsRow(
              label: 'In library',
              value: pluralize(library.trackCount, 'song'),
            ),
          ],
          footer: budget == null
              ? null
              : ProgressLine(
                  value: storage.fractionUsed,
                  height: AppSpace.xxs,
                  color: storage.isOverBudget
                      ? context.music.negative
                      : context.music.accent,
                ),
        ),
        const _DownloadsSection(),
        _LibrarySection(mobile: mobile, library: library),
        SettingsSection(
          title: 'Sync',
          rows: [
            SettingsSwitchRow(
              title: 'Sync automatically',
              subtitle: 'Check for new music each time the app opens.',
              value: mobile.autoSync,
              onChanged: mobile.setAutoSync,
            ),
            if (mobile.isPaired) ...[
              SettingsRow(
                label: mobile.devices.length > 1 ? 'Libraries' : 'Library',
                value: mobile.devices.length > 1
                    ? '${mobile.connectedCount} of ${mobile.devices.length} '
                        'connected'
                    : mobile.server!.name,
              ),
              if (mobile.lastSyncAt != null)
                SettingsRow(
                  label: 'Last sync',
                  value: formatRelativeTime(mobile.lastSyncAt!),
                ),
            ],
          ],
          footer: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!mobile.isPaired) ...[
                const SettingsNote(
                  'No library connected. Everything already downloaded still '
                  'plays; a library is only needed to find new music.',
                ),
                const SizedBox(height: AppSpace.md),
              ],
              SettingsActions([
                SettingsAction(
                  label:
                      mobile.isPaired ? 'Your libraries' : 'Connect a library',
                  onPressed: () => AppNavigator.openSync(context),
                ),
              ]),
            ],
          ),
        ),
        const _LockScreenSection(),
        _RemoveSection(mobile: mobile),
      ],
    );
  }
}

/// How much music this phone can reach, and how much of it it is listing.
///
/// The section that states §11 in numbers. It used to open with a switch called
/// "Show hidden tracks" over a count of songs "on other devices", which framed
/// a perfectly ordinary situation — some of your libraries are asleep — as
/// something the app was withholding. What it says now is a fact about reach:
/// this is what is on the phone, this is what can be played this second and
/// across how many libraries, and this is what is waiting somewhere else.
///
/// The reach figure is counted rather than inferred from the download state,
/// because streaming is the whole point of a paired library: a song on a
/// computer that is awake plays now and is not on this phone, and any count
/// that only knew about downloads would call it missing.
class _LibrarySection extends StatelessWidget {
  const _LibrarySection({required this.mobile, required this.library});

  final MobileController mobile;
  final LibraryStore library;

  @override
  Widget build(BuildContext context) {
    final onPhone = library.downloadedCount;
    final available = mobile.availableTrackCount;

    // This phone always counts as one, and it is the one that cannot go away —
    // which is a product question with a single answer, so it is answered on
    // the controller rather than re-added here. Four screens each doing this
    // arithmetic privately is how "1 library" on one tab came to sit beside
    // "across 2 libraries" on the next.
    final reach = mobile.reachableLibraryCount;

    // The two reasons a song is not in the lists, counted apart — because the
    // way back from each is different and this section offers only one of them.
    //
    // `away` used to be `trackCount - available`, which was wrong the moment a
    // library could be hidden: `availableTrackCount` excludes hidden libraries
    // too, so hiding a *connected* library with five hundred songs moved five
    // hundred songs into the row below and parked them directly above a switch
    // that cannot bring back a single one of them. Reading the store's own
    // counter instead keeps this row meaning what the switch under it does.
    final away = library.hiddenCount;
    final tidiedAway = library.hiddenLibraryTrackCount;
    final showing = mobile.showHiddenTracks;

    return SettingsSection(
      title: 'Your music',
      rows: [
        // The shared word for this figure, not a fifth wording of it. Home,
        // Library, Explore and this row were each counting the same songs and
        // labelling them differently, which read as four measurements rather
        // than one number.
        SettingsRow(
          label: Availability.onDevice,
          value: pluralize(onPhone, 'song'),
        ),
        SettingsRow(
          label: 'Available now',
          value: pluralize(available, 'song'),
          subtitle: reach == 1
              ? 'This phone only — no other library is connected.'
              : 'Across ${pluralize(reach, 'library', 'libraries')}.',
        ),
        if (away > 0)
          SettingsRow(
            label: 'In libraries that are away',
            value: pluralize(away, 'song'),
          ),
        SettingsSwitchRow(
          title: 'List music from libraries that are away',
          subtitle: 'Shows songs whose library is not connected. They sit '
              'greyed out until it is back, and say which one to reconnect to.',
          value: showing,
          onChanged: mobile.setShowHiddenTracks,
        ),
        // Said separately, and deliberately below the switch rather than above
        // it: these songs are out of the lists because somebody put a whole
        // library away, and the way back is to show that library again — not
        // anything on this screen. Folding them into the row above would offer
        // a switch that does nothing for them.
        if (tidiedAway > 0)
          SettingsRow(
            label: 'In hidden libraries',
            value: pluralize(tidiedAway, 'song'),
            subtitle: 'Show the library in Explore to list these again.',
          ),
      ],
      // The second sentence is not a hedge. Liked music is never dropped from a
      // listing, whatever this switch says, so "off" cannot honestly promise
      // that everything on screen plays — and a promise the library breaks four
      // rows later is worse than the caveat.
      footer: SettingsNote(
        showing
            ? 'Your whole collection is listed, whether or not it can be '
                'played this second.'
            : 'Off, the list is what plays now: what is on this phone, and what '
                'is in a connected library, which streams. Anything you have '
                'liked stays listed either way.',
      ),
    );
  }
}

/// Way in to the download settings, showing the two numbers that decide how
/// much of a library fits on the phone.
///
/// "Download" is the word for one song, one album or one playlist being made to
/// exist on this device (§12); "sync" is reserved for the background job that
/// keeps a whole library in step, and it has a screen of its own. The footer
/// here is the one place the difference is spelled out, because it is the
/// difference between music that plays on a plane and music that does not.
class _DownloadsSection extends StatelessWidget {
  const _DownloadsSection();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final budget = mobile.storage.budget;
    final stale = mobile.atOtherQuality;

    void open() => AppNavigator.openDownloads(context);

    return SettingsSection(
      title: 'Downloads',
      rows: [
        SettingsRow(
          label: 'Download quality',
          value: mobile.downloadProfile.label,
          onTap: open,
        ),
        SettingsRow(
          label: 'Storage limit',
          value: budget == null ? 'No limit' : formatBytes(budget),
          mono: budget != null,
          onTap: open,
        ),
        if (stale.isNotEmpty)
          SettingsRow(
            label: 'At another quality',
            value: pluralize(stale.length, 'song'),
            onTap: open,
          ),
      ],
      footer: const SettingsNote(
        'Downloading a song keeps a copy on this phone, so it plays with every '
        'library switched off.',
      ),
    );
  }
}

/// Whether a sync will show itself on the Lock Screen, and why not when it
/// won't.
///
/// Every way this feature fails is silent: the sync runs perfectly and the Lock
/// Screen simply stays empty. That is indistinguishable from a bug unless the
/// app says which of the three things happened — and one of them is a switch in
/// Settings that takes two taps to put right, so leaving somebody to guess
/// would be a poor trade for a section this small.
class _LockScreenSection extends StatefulWidget {
  const _LockScreenSection();

  @override
  State<_LockScreenSection> createState() => _LockScreenSectionState();
}

class _LockScreenSectionState extends State<_LockScreenSection> {
  final _activity = SyncActivity();
  LiveActivityReport? _report;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final report = await _activity.support();
    if (mounted) setState(() => _report = report);
  }

  Future<void> _showSample(BuildContext context) async {
    final shown = await _activity.showSample();
    if (!context.mounted) return;
    showAppMessage(
      context,
      shown
          ? 'Showing a sample for 30 seconds. Lock the phone, or swipe up, and '
              'look at the Lock Screen or the Dynamic Island.'
          : 'iPhone would not show it. The reason is above.',
      isError: !shown,
    );
    // Whether it appeared is the most direct answer this screen has, so the
    // state above is re-read rather than left saying something the attempt has
    // just contradicted.
    await _check();
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    // Nothing is claimed until the platform has answered, and platforms where
    // the idea does not exist say nothing at all rather than explaining an
    // absence nobody noticed.
    if (report == null ||
        report.support == LiveActivitySupport.notThisPlatform) {
      return const SizedBox.shrink();
    }
    final support = report.support;

    final (tone, word) = switch (support) {
      LiveActivitySupport.ready => (StatusTone.positive, 'On'),
      LiveActivitySupport.turnedOff => (StatusTone.caution, 'Turned off'),
      LiveActivitySupport.renamedApart =>
        (StatusTone.caution, 'Installed apart'),
      LiveActivitySupport.missingExtension =>
        (StatusTone.neutral, 'Not installed'),
      LiveActivitySupport.systemTooOld =>
        (StatusTone.neutral, 'Not on this iPhone'),
      LiveActivitySupport.notThisPlatform => (StatusTone.neutral, ''),
    };

    return SettingsSection(
      title: 'Lock Screen progress',
      rows: [
        SettingsRow(
          label: Platform.isAndroid
              ? 'In the notification shade and on the Lock Screen'
              : 'On the Lock Screen and in the Dynamic Island',
          trailing: StatusLabel(word, tone: tone),
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsNote(
            switch (support) {
              // The two platforms are not describing the same behaviour here,
              // and saying so is the point. iOS suspends a backgrounded app
              // within seconds, so the sync stops and the section admits it;
              // Android runs a foreground service and the count really does
              // keep climbing. A shared sentence would have to be false for
              // one of them.
              LiveActivitySupport.ready => Platform.isAndroid
                  ? 'The next sync will show its progress without the app '
                      'being open, and will keep downloading while it does.'
                  : 'The next sync will show its progress without the app '
                      'being open. Downloads still stop when iPhone suspends '
                      'the app, and the card says so when they do.',
              LiveActivitySupport.turnedOff => Platform.isAndroid
                  ? 'Notifications are switched off for this app, so there is '
                      'nowhere to show it. Syncing itself is unaffected.'
                  : 'Live Activities are switched off for this app. Settings → '
                      'Swayve → Live Activities turns them back on.',
              LiveActivitySupport.missingExtension =>
                'This copy of the app was installed without the part that '
                    'draws it. Sideloading tools offer to strip app '
                    'extensions — with a free Apple ID each one uses up an App '
                    'ID, so the option exists for a reason and is easy to '
                    'leave on. Reinstall with extensions kept to get it back.',
              LiveActivitySupport.renamedApart =>
                'The part that draws it was installed under a name that no '
                    'longer sits beneath this app, so iPhone will not run it — '
                    'which is what an empty black card in the Dynamic Island '
                    'means. Sideloading tools give an app a unique name when '
                    'signing with a free Apple ID; this one renamed the app '
                    'without renaming its extension to match. Delete the app, '
                    'clear the tool\'s cache, and install again without '
                    'changing the bundle identifier.',
              LiveActivitySupport.systemTooOld =>
                'Live Activities need iOS 16.2 or newer. Everything else in '
                    'the app works exactly as it does elsewhere.',
              LiveActivitySupport.notThisPlatform => '',
            },
          ),
          if (support.isReady) ...[
            const SizedBox(height: AppSpace.xs),
            SettingsNote(
              Platform.isAndroid
                  ? 'It sits quietly in the shade rather than buzzing: the '
                      'channel is set to silent, so a sync that takes an hour '
                      'never interrupts anything.'
                  : 'On iPhone 14 Pro and later this appears in the Dynamic '
                      'Island as well. Every other iPhone shows it on the Lock '
                      'Screen and in Notification Centre, and never at the top '
                      'of the screen while you are using something else.',
              quiet: true,
            ),
          ],
          if (support == LiveActivitySupport.turnedOff ||
              support.isReady) ...[
            const SizedBox(height: AppSpace.md),
            SettingsActions([
              if (support == LiveActivitySupport.turnedOff)
                SettingsAction(
                  label: 'Open Settings',
                  onPressed: () async {
                    await SyncActivity().openSettings();
                    // Coming back is the moment the answer may have changed,
                    // and a section still saying "turned off" after someone
                    // has just turned it on would be the last thing they read.
                    await _check();
                  },
                ),
              if (support.isReady)
                SettingsAction(
                  label: 'Show a test card',
                  onPressed: () => _showSample(context),
                ),
            ]),
          ],
          // The evidence, when there is a disagreement to see. Two identifiers
          // side by side settle in one glance an argument that otherwise takes
          // a rebuild and a reinstall to have — and a bundle identifier is
          // exactly the kind of thing §46 keeps out of the default view.
          if (report.appId.isNotEmpty || report.extensionId.isNotEmpty)
            SettingsAdvanced(
              rows: [
                if (report.appId.isNotEmpty)
                  SettingsRow(label: 'App', value: report.appId, mono: true),
                if (report.extensionId.isNotEmpty)
                  SettingsRow(
                    label: 'Extension',
                    value: report.extensionId,
                    mono: true,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// The two things on a phone that throw something away.
///
/// At the bottom, away from the switches. Both are recoverable in the way that
/// matters — the music is still in the library it came from — and both say so,
/// because a destructive button over someone's music should never leave them
/// guessing how much it takes.
class _RemoveSection extends StatelessWidget {
  const _RemoveSection({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final downloaded = library.downloadedCount;

    return SettingsSection(
      title: 'Remove',
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'Nothing here touches your libraries. Anything removed can be '
            'downloaded again.',
          ),
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: 'Remove all downloads',
              tone: SettingsActionTone.danger,
              onPressed:
                  downloaded == 0 ? null : () => _confirmRemoveAll(context),
            ),
            if (mobile.isPaired)
              SettingsAction(
                label: 'Disconnect a library',
                tone: SettingsActionTone.quiet,
                onPressed: () => _confirmUnpair(context),
              ),
          ]),
        ],
      ),
    );
  }

  /// Clears every download, through the app's one removal confirmation.
  ///
  /// Written here once and then deleted again: this screen used to compose its
  /// own dialog, which is how the same act came to have three titles and two
  /// ways of reporting the space it freed — "1.2 GB freed." here against
  /// "Freed 1.2 GB." everywhere else. Worse, its own wording promised that
  /// everything could be downloaded again "whenever you want", which is true of
  /// a library on the same Wi‑Fi and false of one that is asleep, lapsed, or
  /// lends without giving.
  ///
  /// [confirmRemoveDownloads] knows all of that, counts what could not be
  /// fetched back, and says so in the register the case deserves. The only
  /// thing this call site still owns is the route to the deletion itself:
  /// clearing the whole phone goes through `removeAllDownloads`, which states
  /// the operation once rather than handing it a list of everything.
  Future<void> _confirmRemoveAll(BuildContext context) async {
    final library = context.read<LibraryStore>();

    await confirmRemoveDownloads(
      context,
      mobile: mobile,
      tracks: library.downloadedTracks,
      title: 'Remove all downloads?',
      confirmLabel: 'Remove all',
      remove: mobile.removeAllDownloads,
    );
  }

  Future<void> _confirmUnpair(BuildContext context) async {
    // Named, because there can be more than one and this only ever disconnects
    // the one the sync controls are pointed at. A button that said "computer"
    // over a phone paired with a laptop and a desktop would be asking somebody
    // to guess which of the two they were about to lose.
    final name = mobile.server?.name;

    final confirmed = await showAdaptiveConfirm(
      context,
      title: name == null ? 'Disconnect this library?' : 'Disconnect $name?',
      message: 'Your downloaded music stays on this phone and keeps playing. '
          'Anything kept only there stops being playable until you connect it '
          'again.',
      confirmLabel: 'Disconnect',
      isDestructive: true,
    );
    if (confirmed) await mobile.unpair();
  }
}

// -------------------------------------------------------------------- shared

/// Which ground the interface stands on.
///
/// Placed directly above [_ColourSection] rather than folded into it, and the
/// two are deliberately not one control. They answer different questions: this
/// one is "is the page black or white", and the one below is "where does the
/// accent come from". Merging them would produce a six-row block in which two
/// unrelated radio groups look like one, and the first thing anybody would try
/// is picking "Light" and "Hold one colour" and wondering why only one of them
/// took effect.
///
/// The default is the system's own answer, and the row says so in those words
/// rather than being an unlabelled third state. Somebody who has already told
/// Windows or iOS which appearance they want has not asked to be asked again —
/// but somebody who wants this one application to disagree with the machine can
/// say so here, and it sticks.
///
/// The dark ground is the one the product is designed in, and the section
/// summary does not pretend otherwise. It is honest rather than apologetic:
/// album artwork is photographic and reads against black the way a record
/// sleeve reads against a shelf, and on a light page covers sit on the paper as
/// bright rectangles instead of as objects. That is a real cost and it is the
/// user's to weigh, not this screen's to hide.
class _AppearanceSection extends StatelessWidget {
  const _AppearanceSection();

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeController>();
    final mode = theme.mode;

    return SettingsSection(
      title: 'Appearance',
      rows: [
        SettingsOptionRow(
          title: 'Follow the system',
          summary: 'Light or dark, whichever this device is set to.',
          selected: mode == ThemeMode.system,
          onTap: () => theme.setMode(ThemeMode.system),
        ),
        SettingsOptionRow(
          title: 'Dark',
          summary: 'The near-black page the app is designed on. Covers read '
              'against it the way a sleeve reads against a shelf.',
          selected: mode == ThemeMode.dark,
          onTap: () => theme.setMode(ThemeMode.dark),
        ),
        SettingsOptionRow(
          title: 'Light',
          summary: 'A white page, for daylight and for sitting beside every '
              'other window on the machine.',
          selected: mode == ThemeMode.light,
          onTap: () => theme.setMode(ThemeMode.light),
        ),
      ],
    );
  }
}

/// Where the interface's one colour comes from.
///
/// The default is the record playing, and that is the interesting setting: the
/// accent is the music's own colour rather than a house colour laid over it.
/// The alternative exists because "the interface changes colour every three
/// minutes" is a genuine objection and not one worth arguing with — so anybody
/// who would rather it held still can pick a colour and keep it.
///
/// The two rows and the swatches are one control rather than two: picking a
/// swatch switches to holding it, and switching to holding adopts the colour
/// that is on screen at that moment. Either half on its own would be a setting
/// that appears to do nothing when it is the only half you touch.
///
/// The swatches are shown *after* normalisation, not as the raw seeds. A colour
/// is put through the same legibility pass a cover's colour gets before it is
/// allowed near the canvas, and showing the seed instead would mean picking a
/// deep maroon and getting something visibly different back.
class _ColourSection extends StatelessWidget {
  const _ColourSection();

  /// A spread of hues rather than a designed palette. What lands on screen is
  /// [AccentPalette.from]'s answer for each one, so these are seeds — the point
  /// of the row is to cover the circle, not to be eight brand colours.
  ///
  /// The first is [AppColors.accent] and stays a constant deliberately, where
  /// almost everything else in this file has moved to `context.music`. Signal
  /// Blue is on offer here as *a colour somebody can pick*, not as the accent
  /// currently in force — reading the live accent would put whatever is playing
  /// into the row twice and make the first swatch mean "the one you already
  /// have" rather than "the house colour".
  ///
  /// Three of the eight are the status hues the product already owns, written
  /// as their names rather than as their hex values. They were identical
  /// literals sitting a few lines from the constants that define them, which is
  /// the arrangement where a palette change lands everywhere except here.
  static const _seeds = <Color>[
    AppColors.accent,
    AppColors.negative,
    Color(0xFFF76B15),
    AppColors.caution,
    AppColors.positive,
    Color(0xFF16C0C0),
    Color(0xFF8E4EC6),
    Color(0xFFE93D82),
  ];

  @override
  Widget build(BuildContext context) {
    final accent = context.watch<AccentController>();
    final following = accent.source == AccentSource.artwork;

    return SettingsSection(
      title: 'Colour',
      rows: [
        SettingsOptionRow(
          title: 'Follow the music',
          summary: 'The accent is taken from the cover of whatever is '
              'playing, and changes with it.',
          selected: following,
          onTap: () => accent.setSource(AccentSource.artwork),
        ),
        SettingsOptionRow(
          title: 'Hold one colour',
          summary: 'Pick a colour and keep it, whatever is playing.',
          selected: !following,
          onTap: () => accent.setSource(AccentSource.fixed),
        ),
      ],
      footer: _Swatches(
        selected: accent.chosenColor,
        dimmed: following,
        onPick: accent.chooseColor,
      ),
    );
  }
}

/// The colours on offer, as a row of filled circles.
class _Swatches extends StatelessWidget {
  const _Swatches({
    required this.selected,
    required this.dimmed,
    required this.onPick,
  });

  /// The seed that was chosen, compared against the raw seeds rather than
  /// against what each swatch paints. The two differ — a swatch shows
  /// [AccentPalette.from]'s answer, and several seeds can normalise onto very
  /// close bases — so matching on the rendered colour would occasionally ring
  /// the wrong circle.
  ///
  /// This can hold a colour that is not in the row at all: switching to "hold
  /// one colour" adopts whatever the artwork accent had reached, and a colour
  /// lifted off a record sleeve will not be one of eight round numbers. Nothing
  /// then shows as selected, and that is the right outcome — the ring means
  /// "this is the one you picked from here", not "this is the colour the
  /// interface is currently wearing". The interface itself is the display of
  /// the current colour; the row is a set of offers. Lighting up the nearest
  /// swatch instead would claim a choice the user never made, and picking that
  /// swatch afterwards would then visibly change the accent while appearing to
  /// be a no-op.
  final Color? selected;

  /// True while the accent is following the music. The row stays live — picking
  /// a colour is how you switch away from following — but it steps back, so it
  /// doesn't read as the setting currently in force.
  final bool dimmed;

  final ValueChanged<Color> onPick;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: dimmed ? 0.5 : 1,
      child: Wrap(
        spacing: AppSpace.sm,
        runSpacing: AppSpace.sm,
        children: [
          for (final seed in _ColourSection._seeds)
            _Swatch(
              seed: seed,
              selected: !dimmed && selected == seed,
              onTap: () => onPick(seed),
            ),
        ],
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.seed,
    required this.selected,
    required this.onTap,
  });

  final Color seed;
  final bool selected;
  final VoidCallback onTap;

  static const _size = 30.0;

  @override
  Widget build(BuildContext context) {
    // The field rather than the mark, and for once the reason is about the
    // control rather than about legibility. A swatch is a filled circle with a
    // tick in it, so by the rule it takes the field anyway — but it is also a
    // *picker*, and what somebody is choosing here is a colour, not a text
    // treatment. The field is the colour; the mark is that colour after it has
    // been darkened enough to be read as type on whichever page is showing.
    // Picking a mint and being shown a pine is the picker lying about its own
    // options, and it would make the row look different in light and dark for a
    // choice that is the same in both.
    final palette = AccentPalette.from(seed);
    final resolved = palette.field;

    return Semantics(
      button: true,
      selected: selected,
      label: 'Accent colour',
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            // The ring sits outside the circle rather than inside it, so a
            // selected swatch is the same size as an unselected one and the row
            // doesn't shift as the selection moves.
            width: AppSizes.minTouchTarget,
            height: AppSizes.minTouchTarget,
            child: Center(
              child: Container(
                width: _size,
                height: _size,
                decoration: BoxDecoration(
                  color: resolved,
                  shape: BoxShape.circle,
                  border: selected
                      ? Border.all(color: context.music.textPrimary, width: 2)
                      : null,
                ),
                child: selected
                    ? Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: palette.onField,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Way in to the sound settings, showing enough state that the trip is only
/// worth making when something actually needs changing.
class _SoundSection extends StatelessWidget {
  const _SoundSection();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();

    final equaliser = switch ((sound.hasEngine, sound.isProcessing)) {
      (false, _) => 'Not on this platform',
      (true, false) => 'Off',
      (true, true) => sound.matchedPreset?.name ?? 'Custom',
    };

    void open() => AppNavigator.openSound(context);

    return SettingsSection(
      title: 'Sound',
      rows: [
        SettingsRow(label: 'Equaliser', value: equaliser, onTap: open),
        SettingsRow(
          label: 'Playing through',
          value: sound.route.name,
          onTap: open,
        ),
      ],
    );
  }
}

/// Only appears where [PlayerController.crossfadeSupported] is true.
///
/// A switch that would move nothing on the other two platforms is worse than
/// no switch at all — it reads as a bug report waiting to happen rather than
/// as a feature that hasn't reached this device yet.
class _CrossfadeSection extends StatelessWidget {
  const _CrossfadeSection();

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerController>();
    if (!player.crossfadeSupported) return const SizedBox.shrink();

    final seconds = player.crossfadeDuration.inSeconds;

    return SettingsSection(
      title: 'Crossfade',
      rows: [
        SettingsSwitchRow(
          title: 'Crossfade between songs',
          subtitle: 'Overlaps the end of one song with the start of the '
              'next, rather than cutting between them.',
          value: player.crossfadeEnabled,
          onChanged: (value) => player.setCrossfadeEnabled(value),
        ),
        if (player.crossfadeEnabled)
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsRow(label: 'Length', value: '${seconds}s', mono: true),
              AppSlider(
                value: seconds.toDouble(),
                min: PlayerController.crossfadeMinDuration.inSeconds
                    .toDouble(),
                max: PlayerController.crossfadeMaxDuration.inSeconds
                    .toDouble(),
                onChanged: (value) => player.setCrossfadeDuration(
                  Duration(seconds: value.round()),
                ),
                semanticLabel: 'Crossfade length',
              ),
            ],
          ),
      ],
    );
  }
}

/// One row, common to both shells: how many plugins are installed, going to
/// the screen that imports, enables, disables and deletes them.
///
/// Not nested inside `_DesktopSettings`/`_MobileSettings` like `_DownloadsSection`
/// is — importing and running a plugin isn't a per-role concern the way
/// downloads and storage are, so it sits at the outer level beside Appearance
/// and Sound instead.
class _PluginsSection extends StatelessWidget {
  const _PluginsSection();

  @override
  Widget build(BuildContext context) {
    final count = context.watch<PluginManager>().installed.length;

    return SettingsSection(
      title: 'Plugins',
      rows: [
        SettingsRow(
          label: 'Manage plugins',
          value: count == 0 ? 'None installed' : '$count installed',
          onTap: () => AppNavigator.openPlugins(context),
        ),
      ],
    );
  }
}

/// What this machine calls itself, on whichever machine is asking.
///
/// Shared by both roles, which is why the example is passed in rather than
/// written here. The field used to be prompted with "My PC" on both — on the
/// desktop that is the right shape of answer, and under a section headed "This
/// phone" it was suggesting the user name their iPhone after a computer, in the
/// one place in the product where "device" is supposed to mean the thing in
/// their hand (§9).
class _DeviceNameSection extends StatefulWidget {
  const _DeviceNameSection({
    required this.title,
    required this.hint,
    required this.example,
    required this.name,
    required this.onRename,
  });

  final String title;
  final String hint;

  /// The greyed-out suggestion in the empty field — a name of the same shape as
  /// the one being asked for.
  final String example;

  final String name;
  final Future<void> Function(String name) onRename;

  @override
  State<_DeviceNameSection> createState() => _DeviceNameSectionState();
}

class _DeviceNameSectionState extends State<_DeviceNameSection> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.name);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: widget.title,
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsNote(widget.hint),
          const SizedBox(height: AppSpace.sm),
          Row(
            children: [
              Expanded(
                child: AppTextField(
                  controller: _controller,
                  hint: widget.example,
                  onSubmitted: widget.onRename,
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              SettingsAction(label: 'Save', onPressed: _save),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    await widget.onRename(_controller.text);
    if (mounted) showAppMessage(context, 'Name updated.');
  }
}

/// Version, and the only place in the app that can reach the internet.
class _AboutSection extends StatefulWidget {
  const _AboutSection();

  @override
  State<_AboutSection> createState() => _AboutSectionState();
}

class _AboutSectionState extends State<_AboutSection> {
  static const _checker = UpdateChecker();

  bool _checking = false;
  ReleaseInfo? _latest;
  String? _outcome;

  AppDatabase get _db => context.read<AppDatabase>();

  bool get _autoCheck => _db.getBoolSetting(SettingKeys.checkForUpdates);

  @override
  void initState() {
    super.initState();
    // Only ever runs when the setting has been turned on deliberately.
    if (_autoCheck) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _check(quiet: true));
    }
  }

  Future<void> _check({bool quiet = false}) async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _outcome = null;
    });

    final result = await _checker.check();
    if (!mounted) return;

    setState(() {
      _checking = false;
      _latest = result.release;
      // An automatic check stays silent unless it has news; only a check the
      // user asked for reports back either way.
      _outcome = switch (result.outcome) {
        UpdateOutcome.updateAvailable => null,
        UpdateOutcome.upToDate =>
          quiet ? null : "You're on the latest version.",
        UpdateOutcome.noReleases =>
          quiet ? null : 'No releases have been published yet.',
        UpdateOutcome.unreachable =>
          quiet ? null : "Couldn't reach GitHub just now.",
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    final update = _latest;
    final hasUpdate = update != null && update.isNewerThanThisBuild;

    return SettingsSection(
      title: 'About',
      rows: [
        const SettingsRow(label: 'Version', value: kAppVersion, mono: true),
        if (hasUpdate)
          SettingsRow(
            label: '${update.name} is available',
            subtitle: 'You have $kAppVersion.',
            trailing: const StatusLabel('New', tone: StatusTone.active),
          ),
        SettingsSwitchRow(
          title: 'Check GitHub for updates',
          subtitle: 'The only thing here that reaches the internet on its '
              'own. Off by default. It sends nothing about you or your music — '
              'just asks what the newest release is.',
          value: _autoCheck,
          onChanged: (value) {
            setState(
              () => _db.setBoolSetting(SettingKeys.checkForUpdates, value),
            );
            if (value) _check(quiet: true);
          },
        ),
      ],
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'Swayve. Your music, on your devices. Nothing leaves your home '
            'network — no accounts, no cloud, no streaming service.',
          ),
          if (_outcome != null) ...[
            const SizedBox(height: AppSpace.xs),
            SettingsNote(_outcome!, quiet: true),
          ],
          const SizedBox(height: AppSpace.md),
          SettingsActions([
            SettingsAction(
              label: 'Check now',
              busy: _checking,
              onPressed: _checking ? null : _check,
            ),
            SettingsAction(
              label: hasUpdate ? 'Get it' : 'Releases',
              tone: hasUpdate
                  ? SettingsActionTone.primary
                  : SettingsActionTone.quiet,
              onPressed: () => _open(update?.page ?? releasesPage()),
            ),
          ]),
          SettingsAdvanced(
            rows: [
              SettingsRow(
                label: 'Sync protocol',
                value: '$kProtocolVersion',
                mono: true,
              ),
              // Worth showing because the two kinds of id behave differently
              // when the app is reinstalled: one the system assigns comes back
              // the same and rejoins the pairing the computer already has, one
              // this app generated does not and arrives as a new device.
              if (DeviceIdentity.isSystemAssigned)
                const SettingsRow(
                  label: 'Device ID',
                  // "Assigned by Android" is the part that matters: it is what
                  // makes reinstalling the app rejoin the pairing rather than
                  // arrive as a second phone.
                  value: 'Assigned by Android',
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _open(Uri url) async {
    // No context on purpose: this is the releases page, which ends in a
    // download. See _openReleases in mobile_sync_screen.dart.
    final opened = await openExternalUrl(url);
    if (opened || !mounted) return;
    showAppMessage(context, 'Open $url in a browser to download it.');
  }
}
