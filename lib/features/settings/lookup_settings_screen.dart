import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/database/app_database.dart';
import '../../core/widgets/app_page.dart';
import 'settings_kit.dart';

/// The two places this app will reach out to about your music, and the
/// switches that stop it.
///
/// Desktop-only, and always shown inside the settings pane — there is nowhere
/// else in the desktop shell that leads here — so this never wraps itself in
/// a `Scaffold`.
class LookupSettingsScreen extends StatelessWidget {
  const LookupSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: 'Looking things up',
      slivers: [SettingsList.sliver(children: const [_LookupSection()])],
    );
  }
}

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
