import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/localization/translation_service.dart';
import '../../core/utils/external_url.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart';
import '../../design/design.dart';
import 'settings_kit.dart';

/// The switch and the token that together let this device ask Genius for a
/// playing song's crowd-sourced annotations.
///
/// Unlike [LookupSettingsScreen], this is reachable from both platforms — a
/// lyrics view has to work wherever a song is playing, mobile included —
/// so it follows the `embedded` pattern `SoundSettingsScreen` and
/// `PluginsSettingsScreen` already use for a screen that is sometimes pushed
/// on its own (mobile) and sometimes hosted inside the desktop settings
/// pane's content region: [embedded] suppresses the back button and the
/// `Scaffold` a pane already supplies. See `lib/core/lyrics/lyrics_service
/// .dart` for the full shape of what these two controls gate.
class LyricsSettingsScreen extends StatelessWidget {
  const LyricsSettingsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final page = AppPage(
      title: 'Lyrics & Annotations',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      slivers: [
        SettingsList.sliver(
          children: const [
            _LyricsLookupSection(),
            _GeniusTokenSection(),
            _LyricsTranslationSection(),
          ],
        ),
      ],
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }
}

class _LyricsLookupSection extends StatefulWidget {
  const _LyricsLookupSection();

  @override
  State<_LyricsLookupSection> createState() => _LyricsLookupSectionState();
}

class _LyricsLookupSectionState extends State<_LyricsLookupSection> {
  @override
  Widget build(BuildContext context) {
    final db = context.read<AppDatabase>();

    return SettingsSection(
      title: 'Lyrics & Annotations',
      rows: [
        SettingsSwitchRow(
          title: 'Genius annotations',
          subtitle:
              'Sends a title and artist to Genius to verify the song '
              'and fetch what people have written about specific lines. '
              'Needs the token below as well. The lyric text itself comes '
              'from LRCLIB and needs neither this switch nor a token.',
          value: db.getBoolSetting(SettingKeys.lyricsLookup),
          onChanged: (value) => setState(
            () => db.setBoolSetting(SettingKeys.lyricsLookup, value),
          ),
        ),
      ],
      footer: const SettingsNote(
        'Off until you ask for it, and only sends the name of the song being '
        'looked up — never anything about you.',
      ),
    );
  }
}

/// Modelled on `DeviceNameSection` in `settings_kit.dart`: a controller, a
/// field and a Save button, reading and writing straight through the
/// database rather than through a controller class of its own — there is
/// only ever one token, and it needs nothing between the field and the
/// setting it fills in.
class _GeniusTokenSection extends StatefulWidget {
  const _GeniusTokenSection();

  @override
  State<_GeniusTokenSection> createState() => _GeniusTokenSectionState();
}

class _GeniusTokenSectionState extends State<_GeniusTokenSection> {
  late final AppDatabase _db = context.read<AppDatabase>();
  late final TextEditingController _controller = TextEditingController(
    text: _db.getSetting(SettingKeys.geniusApiToken) ?? '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SettingsSection(
      title: 'Genius token',
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SettingsNote(
            'A free Client Access Token from your own Genius account. Nobody '
            'else\'s token works here, and this one is only ever sent to '
            'Genius itself.',
          ),
          const SizedBox(height: AppSpace.sm),
          Row(
            children: [
              Expanded(
                child: AppTextField(
                  controller: _controller,
                  hint: 'Genius Client Access Token',
                  onSubmitted: (_) => _save(),
                ),
              ),
              const SizedBox(width: AppSpace.sm),
              SettingsAction(label: 'Save', onPressed: _save),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
          GestureDetector(
            onTap: () => openExternalUrl(
              Uri.parse('https://genius.com/api-clients'),
              context: context,
            ),
            child: Text(
              'Get a free token at genius.com/api-clients',
              style: AppType.metadata.copyWith(
                color: context.music.accent,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _save() {
    _db.setSetting(SettingKeys.geniusApiToken, _controller.text.trim());
    showAppMessage(context, 'Token saved.');
  }
}

/// Translation and romanization under a lyric line — two switches with two
/// very different costs. A romanization is offline and free and needs no
/// asking; a translation sends the line itself to whatever
/// [TranslationService] is using, which is exactly the reason
/// [TranslatableText] already asks before its first tap — this mirrors that
/// same consent, so somebody who has already agreed once here is not asked
/// again by the lyrics screen, and vice versa.
class _LyricsTranslationSection extends StatefulWidget {
  const _LyricsTranslationSection();

  @override
  State<_LyricsTranslationSection> createState() =>
      _LyricsTranslationSectionState();
}

class _LyricsTranslationSectionState extends State<_LyricsTranslationSection> {
  @override
  Widget build(BuildContext context) {
    final db = context.read<AppDatabase>();

    return SettingsSection(
      title: 'Translation',
      rows: [
        SettingsSwitchRow(
          title: 'Translate lyrics',
          subtitle:
              'Shows an English line under each lyric, sent to a '
              'translation service run by someone else.',
          value: db.getBoolSetting(SettingKeys.translateLyrics),
          onChanged: _setTranslateLyrics,
        ),
        SettingsSwitchRow(
          title: 'Show pronunciation',
          subtitle:
              'A romanized line under lyrics written in another '
              'script. Computed on this device — nothing is sent anywhere.',
          value: db.getBoolSetting(SettingKeys.lyricsPronunciation),
          onChanged: (value) => setState(
            () => db.setBoolSetting(SettingKeys.lyricsPronunciation, value),
          ),
        ),
      ],
      footer: const SettingsNote(
        'Pronunciation is free and offline. Translation sends the lyric '
        'line itself, not just a title, and asks before it is ever turned on.',
      ),
    );
  }

  Future<void> _setTranslateLyrics(bool value) async {
    final db = context.read<AppDatabase>();

    if (!value) {
      // Turning off costs nothing and needs no confirmation — only sending
      // data does.
      setState(() => db.setBoolSetting(SettingKeys.translateLyrics, false));
      return;
    }

    final service = context.read<TranslationService>();

    if (!service.enabled) {
      final agreed = await showAdaptiveConfirm(
        context,
        title: 'Translate titles?',
        // The same facts `TranslatableText._tap` states, in the same order —
        // this is the same underlying switch, and it should read the same
        // wherever it is turned on.
        message:
            'Song and artist names are sent to ${service.sourceName}, a '
            'translation service run by someone else, so they can be '
            'translated. Your audio is not sent, and nothing about what you '
            'have played is sent. The original titles are kept, and you can '
            'turn this off again at any time.',
        confirmLabel: 'Turn on',
        cancelLabel: 'Not now',
      );
      if (!agreed || !mounted) return;
      await service.setEnabled(true);
      if (!mounted) return;
    }

    final agreedToLyrics = await showAdaptiveConfirm(
      context,
      title: 'Translate lyrics?',
      message:
          'Whole lyric lines — not just a title — are sent to '
          '${service.sourceName} so an English line can be shown '
          'underneath each one. You can turn this off again at any time.',
      confirmLabel: 'Turn on',
      cancelLabel: 'Not now',
    );
    if (!agreedToLyrics || !mounted) return;

    setState(() => db.setBoolSetting(SettingKeys.translateLyrics, true));
  }
}
