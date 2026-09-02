import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import 'settings_kit.dart';

/// The places this app will reach out to about your music, and the switches
/// that stop it.
///
/// Reachable from both platforms, which it did not used to be. Two of the
/// three switches below govern lookups only the desktop performs, and while
/// those were the only two here this lived inside the desktop settings pane
/// and nowhere else. The wordmark switch is the one that changed that: an
/// artist page exists on a phone as much as on a computer, so the lookup runs
/// there, and a consent that cannot be reached on the device performing the
/// lookup is the exact thing [_LookupSection]'s own comment says a consent
/// is not.
///
/// So it follows the `embedded` pattern `LyricsSettingsScreen`,
/// `SoundSettingsScreen` and `PluginsSettingsScreen` already use for a screen
/// that is sometimes pushed on its own (mobile) and sometimes hosted inside
/// the desktop settings pane's content region: [embedded] suppresses the back
/// button and the `Scaffold` a pane already supplies.
class LookupSettingsScreen extends StatelessWidget {
  const LookupSettingsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final page = AppPage(
      title: 'Looking things up',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      slivers: [
        SettingsList.sliver(children: const [_LookupSection()]),
      ],
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }
}

/// Both were previously reachable only through the dialog that asks for them
/// the first time — which meant they could be turned on and never turned off
/// again, from anywhere. A consent you cannot withdraw is not a consent, and
/// the switch that grants it should live where somebody would go looking for
/// it rather than behind the feature that happens to need it.
///
/// A switch each rather than one between them, deliberately, and the same
/// reasoning the setting keys already carry: these are different
/// organisations receiving different words. Agreeing to send an album title
/// to MusicBrainz is not agreeing to send an artist's name to Wikipedia, and
/// neither is agreeing to send it to TheAudioDB.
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
          subtitle:
              'Sends an album and artist name to MusicBrainz, the open '
              'music encyclopaedia, to fill in titles, track numbers and '
              'years. Nothing is changed without you seeing it first.',
          value: db.getBoolSetting(SettingKeys.metadataLookup),
          onChanged: (value) => set(SettingKeys.metadataLookup, value),
        ),
        SettingsSwitchRow(
          title: 'Artist biographies and pictures',
          subtitle:
              'Sends an artist name to Wikipedia and Wikimedia Commons. '
              'What comes back is stored on this computer so it still reads '
              'with no connection, and it keeps its credit and licence.',
          value: db.getBoolSetting(SettingKeys.artistLookup),
          onChanged: (value) => set(SettingKeys.artistLookup, value),
        ),
        SettingsSwitchRow(
          title: 'Artist wordmarks',
          subtitle:
              'Sends an artist name to MusicBrainz, to find their id, '
              'and then to TheAudioDB, to find the logo their name is set in. '
              'The picture is saved here so the page draws it with no '
              'connection. Turning this off stops new lookups and keeps the '
              'ones you already have.',
          value: db.getBoolSetting(SettingKeys.artistWordmarks),
          onChanged: (value) => set(SettingKeys.artistWordmarks, value),
        ),
      ],
      footer: const SettingsNote(
        'All three are off until you ask for them, all three are asked for one '
        'album or one artist at a time, and none of them sends anything about '
        'you — only the name of the thing being looked up. Your files never '
        'leave this device.',
      ),
    );
  }
}
