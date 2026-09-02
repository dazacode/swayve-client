import 'package:material_ui/material_ui.dart';

import '../../app/theme/platform.dart';
import '../../core/widgets/adaptive.dart';
// For [showAppMessage] — hiding its own `EmptyState`/`SectionHeader`, which
// are older duplicates of the ones `design/design.dart` already provides.
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../core/widgets/app_input.dart';
import '../../design/design.dart';

// ---------------------------------------------------------------------------
// The settings kit.
//
// Settings is the product in utility mode: dense, scannable, quiet. There is no
// hero type on these screens and no card around anything — a section is a
// utility label followed by rows sitting directly on the canvas, separated by a
// hairline and a gap (§7).
//
// The widgets below are the whole vocabulary every settings screen is built
// from. They used to live inside `settings_screen.dart` itself, which is how
// three near-identical chips and two near-identical option rows came to be
// scattered across the feature before being folded in here; `settings_screen.dart`
// and every per-category settings screen (`sound_settings_screen.dart`,
// `download_settings_screen.dart`, `plugins_settings_screen.dart`, and the rest)
// import them from here. They are deliberately not public API: nothing outside
// `features/settings` should reach for them until they have earned a place in
// `lib/design/components`.
//
// `SettingsNavRow` and `AdaptiveSettingsGroup` are the exception to "no card":
// they are for a *navigation* list — the root screen on mobile, the category
// pane on desktop — not for settings content, and iOS and Android disagree
// about what a navigation list looks like. Every other widget here still means
// what §7 says: nothing inside a settings screen's own content sits in a card.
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
          if (header != null) ...[const SizedBox(height: AppSpace.md), header!],
          if (rows.isNotEmpty) ...[
            const SizedBox(height: AppSpace.xs),
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const Divider(),
              rows[i],
            ],
          ],
          if (footer != null) ...[const SizedBox(height: AppSpace.md), footer!],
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
                    style: AppType.metadata.copyWith(
                      color: music.textSecondary,
                    ),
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
                style: (mono ? AppType.monoSmall : AppType.metadata).copyWith(
                  color: valueColor ?? music.textSecondary,
                ),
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
                      style: AppType.metadata.copyWith(
                        color: music.textSecondary,
                      ),
                    ),
                  ],
                  if (note != null) ...[
                    const SizedBox(height: AppSpace.xs),
                    Text(
                      note!,
                      style: AppType.caption.copyWith(
                        color: music.textDisabled,
                      ),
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
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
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
                style: (mono ? AppType.monoSmall : AppType.metadata).copyWith(
                  color: color,
                ),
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
  const SettingsAdvanced({
    required this.rows,
    this.label = 'Advanced',
    super.key,
  });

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
            constraints: const BoxConstraints(
              minHeight: AppSizes.minTouchTarget,
            ),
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
      SettingsActionTone.primary => FilledButton(
        onPressed: action,
        style: style,
        child: child,
      ),
      SettingsActionTone.secondary => OutlinedButton(
        onPressed: action,
        style: style,
        child: child,
      ),
      SettingsActionTone.quiet => TextButton(
        onPressed: action,
        style: style,
        child: child,
      ),
      SettingsActionTone.danger => TextButton(
        onPressed: action,
        style: style.copyWith(
          // Both colours are read here rather than inside the resolver: a
          // `WidgetStateProperty` outlives the build that made it, and a
          // closure that reaches for a theme through a captured
          // `BuildContext` is one that can be asked after its element has
          // gone.
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? disabledInk : dangerInk,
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

/// One navigation row on a settings root list or desktop pane: an icon in a
/// coloured badge, a label, the current value, a chevron.
///
/// Kept apart from [SettingsRow] rather than adding a badge to it: a badge on
/// every value row in a detail screen would be forty repeated glyphs telling
/// nobody anything, and this is the one place — the menu you navigate the
/// feature *from* — where a splash of colour per topic is what a native
/// settings app actually does on both platforms in the reference screenshots.
class SettingsNavRow extends StatelessWidget {
  const SettingsNavRow({
    required this.icon,
    required this.iconSeed,
    required this.label,
    required this.onTap,
    this.value,
    super.key,
  });

  final IconData icon;

  /// The colour the badge is built from — decorative, one per topic, not a
  /// status.
  final Color iconSeed;

  final String label;
  final String? value;
  final VoidCallback onTap;

  static const _badge = 30.0;

  @override
  Widget build(BuildContext context) {
    final music = context.music;
    final palette = AccentPalette.from(iconSeed);

    return _Pressable(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: AppSizes.minTouchTarget),
        padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
        child: Row(
          children: [
            Container(
              width: _badge,
              height: _badge,
              decoration: BoxDecoration(
                color: palette.field,
                borderRadius: AppRadii.allSmall,
              ),
              child: Icon(icon, size: 17, color: palette.onField),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(child: Text(label, style: AppType.body)),
            if (value != null) ...[
              const SizedBox(width: AppSpace.md),
              Flexible(
                child: Text(
                  value!,
                  style: AppType.metadata.copyWith(color: music.textSecondary),
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            const SizedBox(width: AppSpace.xs),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: music.textDisabled,
            ),
          ],
        ),
      ),
    );
  }
}

/// A cluster of [SettingsNavRow]s, rendered the way each platform's own
/// settings app groups a menu.
///
/// iOS keeps the flat, hairline-divided list the rest of this kit already
/// uses for settings *content* (§7) — a navigation list is still a list there.
/// Android groups rows into a rounded, raised card instead, which is how the
/// stock Settings app and every OEM skin present a menu; [context.music.surfaceRaised]
/// and [AppRadii.allLarge] are the same "raised container" tokens
/// [AdaptiveSegmentedControl] already uses, not a new visual language.
///
/// Scoped to navigation lists on purpose — every [SettingsSection] inside a
/// settings screen's own content stays card-free on both platforms. Only the
/// menu you navigate the feature from looks native to the platform; what's
/// inside a topic still reads as one product.
class AdaptiveSettingsGroup extends StatelessWidget {
  const AdaptiveSettingsGroup({required this.rows, this.header, super.key});

  final String? header;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final music = context.music;

    final divided = <Widget>[
      for (var i = 0; i < rows.length; i++) ...[
        if (i > 0) Divider(height: 1, color: music.divider),
        rows[i],
      ],
    ];

    final headerWidget = header == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(
              left: AppSpace.xs,
              bottom: AppSpace.xs,
            ),
            child: UtilityLabel(header!),
          );

    final body = AppPlatform.isCupertino
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: divided,
          )
        : Container(
            decoration: BoxDecoration(
              color: music.surfaceRaised,
              borderRadius: AppRadii.allLarge,
            ),
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: divided,
            ),
          );

    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [?headerWidget, body],
      ),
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

/// What this machine calls itself, on whichever machine is asking.
///
/// Shared by both roles, which is why the example is passed in rather than
/// written here. The field used to be prompted with "My PC" on both — on the
/// desktop that is the right shape of answer, and under a section headed "This
/// phone" it was suggesting the user name their iPhone after a computer, in the
/// one place in the product where "device" is supposed to mean the thing in
/// their hand (§9).
class DeviceNameSection extends StatefulWidget {
  const DeviceNameSection({
    required this.title,
    required this.hint,
    required this.example,
    required this.name,
    required this.onRename,
    super.key,
  });

  final String title;
  final String hint;

  /// The greyed-out suggestion in the empty field — a name of the same shape as
  /// the one being asked for.
  final String example;

  final String name;
  final Future<void> Function(String name) onRename;

  @override
  State<DeviceNameSection> createState() => _DeviceNameSectionState();
}

class _DeviceNameSectionState extends State<DeviceNameSection> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.name,
  );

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

/// The scroll view every settings screen uses.
///
/// A column of sections rather than a lazy list, which §11 allows: these are a
/// dozen fixed rows, not a library. The width is capped because a label at one
/// end of a 3000px window and its value at the other is not a row anybody can
/// read across.
///
/// [SettingsList.sliver] is the same thing as a sliver, which is what
/// [AppPage] takes now. It is the *whole* of what those fourteen settings
/// screens had to change to get a real collapsing iOS large title, and the
/// reason is visible above: this was never a lazy list. It is a `ListView`
/// holding exactly one child, so nothing is lost by handing that child over
/// as a `SliverToBoxAdapter` instead — there was no laziness here to give up.
class SettingsList extends StatelessWidget {
  const SettingsList({required this.children, super.key});

  final List<Widget> children;

  /// This list's content as a sliver, for [AppPage]'s `slivers:`.
  static Widget sliver({required List<Widget> children}) =>
      _SettingsSliver(children: children);

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: EdgeInsets.only(
        bottom: AppSpace.xxl + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AppSizes.maxProseWidth),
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

/// [SettingsList] as a sliver — see [SettingsList.sliver].
///
/// A widget rather than a function so the bottom padding stays read from the
/// `BuildContext` at the point it is laid out. That number is the native tab
/// bar and mini player's measured height on iOS 26, and it changes when
/// playback starts or a sheet opens; resolving it once in a caller's build
/// would freeze the clearance at whatever the chrome happened to be then.
class _SettingsSliver extends StatelessWidget {
  const _SettingsSliver({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: EdgeInsets.only(
        bottom: AppSpace.xxl + MediaQuery.paddingOf(context).bottom,
      ),
      sliver: SliverToBoxAdapter(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AppSizes.maxProseWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}
