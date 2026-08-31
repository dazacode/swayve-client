import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/localization/title_display.dart';
import '../../core/localization/translation_service.dart';
import '../../core/plugins/plugin_host_context.dart';
import '../../core/services/accent_controller.dart';
import '../../core/services/theme_controller.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import 'settings_kit.dart';
import 'title_display_controller.dart';

/// Which ground the interface stands on, where its one colour comes from, and
/// which of a song's names it prints.
///
/// The third of those is the newest and looks, at first glance, like it belongs
/// somewhere else. It was placed here rather than under Library because it is
/// not a fact about the library: nothing on this screen edits a song, and the
/// name a record was released under survives every switch on it. What a title
/// is *shown* as is the same kind of question as whether the page is black or
/// white, and this is the only screen about how the app presents itself that
/// both shells offer.
///
/// The translation switch then follows the choice it exists to fill, rather
/// than going where the app's other network consents live. That would have been
/// "Looking things up" — MusicBrainz and Wikipedia sit there for exactly this
/// reason — and it was rejected on one fact: that screen is desktop-only, so
/// filing the switch there would have left a phone showing an option for
/// translated titles with no way to permit the translation. A consent is worth
/// grouping with other consents right up until the grouping costs half the
/// product the ability to give it.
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
      slivers: [
        SettingsList.sliver(
          children: [
            const _AppearanceSection(),
            const _ColourSection(),
            // Only where there is somewhere to draw one. `video_player` covers
            // Android and iOS, and so does the plugin host's own web-embed
            // answer, so the desktops have never been able to show a moving
            // cover and a switch offering them one would be a switch that
            // changes nothing — the same rule the player's overflow menu
            // already applies to the video and visualiser rows.
            if (PluginHostContext.supportedEmbedsHere().isNotEmpty)
              const _MotionSection(),
            const _SongTitlesSection(),
            const _TranslationSection(),
          ],
        ),
      ],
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
          summary:
              'The near-black page the app is designed on. Covers read '
              'against it the way a sleeve reads against a shelf.',
          selected: mode == ThemeMode.dark,
          onTap: () => theme.setMode(ThemeMode.dark),
        ),
        SettingsOptionRow(
          title: 'Light',
          summary:
              'A white page, for daylight and for sitting beside every '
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
          summary:
              'The accent is taken from the cover of whatever is '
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

/// Whether the record's own moving cover plays behind Now Playing.
///
/// ## Why this is on by default, on a screen where the last section is not
///
/// [_TranslationSection] below is off on a fresh install and its doc explains
/// why at length: it sends words describing somebody's music to a company that
/// is not us, and a setting like that is not one to arrive already agreed to.
/// None of that reasoning reaches this row, and it is worth saying which part
/// fails rather than leaving the difference to look arbitrary.
///
/// Nothing here is a consent, because nothing here decides whether the app
/// talks to anybody. A moving cover is fetched by a plugin somebody installed
/// and gave credentials to, through the same lookup the player's "Show moving
/// visual" row has always made, and the answer is streamed into a surface and
/// forgotten — no file, no cache on disk, nothing kept. What is left once that
/// is taken away is a question about how the page looks: a few seconds of
/// square video looping behind the artwork, or the blurred still of the same
/// artwork. That is the same kind of question as light-or-dark two sections
/// up, and it is answered the same way.
///
/// ## What the subtitle does and does not claim
///
/// It says the cover is the record's own and that it comes from the service,
/// because both are true and both are the reason somebody would want it. It
/// does not say "uses mobile data", which was the obvious thing to add and is
/// the wrong thing to add: this app has no data-saver preference for such a
/// warning to be actionable against, so the sentence would be a worry with
/// nothing attached to it. The honest version of that concern is a data-saver
/// setting, and if one is ever added this is the first row that should read
/// it — see [SettingKeys.movingVisuals].
///
/// Somebody who has asked their system to reduce motion is never shown one
/// whatever this says, and the switch is left alone rather than forced off to
/// match: the system preference is an override, not an edit of a choice
/// somebody made here, and turning reduce-motion off again should give back
/// the setting they had. `_NowPlayingScreenState._wantsAmbient` is where the
/// two are combined.
class _MotionSection extends StatefulWidget {
  const _MotionSection();

  @override
  State<_MotionSection> createState() => _MotionSectionState();
}

class _MotionSectionState extends State<_MotionSection> {
  @override
  Widget build(BuildContext context) {
    // Read from the database directly, the way the lyrics screen's own
    // switches are, rather than through a controller of its own. A controller
    // exists to publish a value the whole app watches — the ground, the
    // accent, the title language all do — and exactly one widget in the app
    // reads this one, on a screen that is already rebuilt when it opens.
    final db = context.read<AppDatabase>();

    return SettingsSection(
      title: 'Motion',
      rows: [
        SettingsSwitchRow(
          title: 'Moving visuals',
          subtitle:
              'Where a service has one, the record\'s own moving cover '
              'plays behind the song on the player instead of the still '
              'artwork.',
          value: db.getBoolSetting(SettingKeys.movingVisuals, fallback: true),
          onChanged: (value) => setState(
            () => db.setBoolSetting(SettingKeys.movingVisuals, value),
          ),
        ),
      ],
      footer: const SettingsNote(
        'Nothing is downloaded or kept. Songs whose service has no moving '
        'cover are unaffected, and so is every song already on this device.',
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

/// Which of a song's names goes on the row, when it has more than one.
///
/// Three options rather than two, and the third is the default. "Original" and
/// "Translated" on their own each hide something from somebody — the first
/// leaves a library nobody in the house can read, the second replaces the name
/// the record actually has with a machine's rendering of it — whereas showing
/// both costs nothing at all to the overwhelming majority of libraries, where
/// there is only ever one name and all three options look identical.
///
/// The footer is the most important text on this screen and is deliberately
/// blunt about the thing people are right to worry about. A translation feature
/// that quietly rewrites a music library is a real product that has really
/// shipped, and somebody who has spent years tagging files has every reason to
/// assume this is one. So the section says, in the plainest words available,
/// that it is not: this changes what is printed and nothing else, and the
/// original comes back intact the moment it is asked for. The rejected wording
/// was the reassuring-but-vague kind — "your library is safe" — which is what
/// you write when you do not want to be pinned to a specific claim. The claim
/// here is specific because it is true and because it is checkable.
class _SongTitlesSection extends StatelessWidget {
  const _SongTitlesSection();

  @override
  Widget build(BuildContext context) {
    final titles = context.watch<TitleDisplayController>();
    final mode = titles.mode;

    return SettingsSection(
      title: 'Song titles',
      rows: [
        SettingsOptionRow(
          title: 'Original',
          summary: 'The title the song was released under, in its own script.',
          selected: mode == TitleDisplay.original,
          onTap: () => titles.setMode(TitleDisplay.original),
        ),
        SettingsOptionRow(
          title: 'Translated',
          summary:
              'The translated title where one is known. Songs without one '
              'are shown as they are.',
          selected: mode == TitleDisplay.translated,
          onTap: () => titles.setMode(TitleDisplay.translated),
        ),
        SettingsOptionRow(
          title: 'Original + Translation',
          summary:
              'The original, with the translation on a second line where '
              'there is one.',
          selected: mode == TitleDisplay.both,
          onTap: () => titles.setMode(TitleDisplay.both),
        ),
      ],
      footer: const SettingsNote(
        'This changes what is shown and nothing else. The title a song was '
        'released under is kept exactly as it is — never edited, never '
        'replaced — and switching back to Original brings it straight back.',
      ),
    );
  }
}

/// The switch that lets a name leave the device, and the one thing on this
/// screen that has a cost worth stating.
///
/// Off on a fresh install, and off is a decision rather than a placeholder.
/// Everything else on this screen is a matter of taste and takes effect against
/// data the app already holds; this one sends words somebody's music is
/// described by to a company that is not us, and a setting like that is not one
/// to arrive already agreed to. It is the same reasoning `SettingKeys`
/// already carries for the desktop's MusicBrainz and Wikipedia switches.
///
/// Its subtitle says what is sent and what is not, in that order, and then says
/// the reversal is real. The temptation in both directions was strong and both
/// were declined. Scare copy — warning icons, "third parties", a paragraph
/// about data — would be dishonest about a feature that sends a song title and
/// an artist name and nothing else, and would make the honest thing to do look
/// dangerous. Marketing copy — "unlock your global library" — would be worse,
/// because it would be selling somebody a decision instead of describing one.
/// What is left is the register the rest of these screens are written in: this
/// is what it does, this is what it does not do, and you can undo it.
///
/// The service is named, and named by asking the service object rather than by
/// writing "MyMemory" into this file. Naming it at all is the precedent the
/// desktop's lookup switches set — "sends an album and artist name to
/// MusicBrainz" is a sentence somebody can check, and "sends it to a partner"
/// is not — and reading [TranslationService.sourceName] is what keeps that
/// sentence true if the source behind it is ever swapped. Copy that hard-coded
/// the provider would quietly become a lie the day it changed, which is worse
/// than never having named it.
///
/// The footer exists because the sentence it contains is the one that stops
/// this switch from looking like the on/off for the whole feature. It is not.
/// A plugin that publishes an English title alongside a Japanese one has
/// already done the work, and a romanisation is arithmetic on a table that runs
/// on this device — neither needs the network, so neither is gated here.
/// Turning this off narrows what the app can find out; it does not blank the
/// column.
class _TranslationSection extends StatelessWidget {
  const _TranslationSection();

  @override
  Widget build(BuildContext context) {
    final translation = context.watch<TranslationService>();

    return SettingsSection(
      title: 'Translation',
      rows: [
        SettingsSwitchRow(
          title: 'Translate titles',
          subtitle:
              'Sends song and artist names to ${translation.sourceName}, '
              'a translation service run by someone else, so they can be '
              'translated. It does not send your audio, and it does not send '
              'anything about what you have played. You can turn it off again '
              'whenever you like.',
          value: translation.enabled,
          // The write is a round trip to the settings table, and the row is
          // already drawn from the service rather than from local state — so
          // there is nothing here to await and nothing to do with a failure
          // that the switch failing to move would not already have said.
          onChanged: (value) => unawaited(translation.setEnabled(value)),
        ),
      ],
      footer: const SettingsNote(
        'Titles a plugin published itself, and romanisations this device works '
        'out on its own, need neither the network nor this switch. They are '
        'there whether it is on or off.',
      ),
    );
  }
}
