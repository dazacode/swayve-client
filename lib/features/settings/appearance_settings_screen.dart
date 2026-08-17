import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/services/accent_controller.dart';
import '../../core/services/theme_controller.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import 'settings_kit.dart';

/// Which ground the interface stands on, and where its one colour comes from.
class AppearanceSettingsScreen extends StatelessWidget {
  const AppearanceSettingsScreen({super.key, this.embedded = false});

  /// True when rendered inside the desktop settings pane.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final page = AppPage(
      title: 'Appearance',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      body: const SettingsList(
        children: [
          _AppearanceSection(),
          _ColourSection(),
        ],
      ),
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }
}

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

/// The default is the record playing, and that is the interesting setting: the
/// accent is the music's own colour rather than a house colour laid over it.
///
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
