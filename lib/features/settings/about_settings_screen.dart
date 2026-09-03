import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/app_info.dart';
import '../../core/database/app_database.dart';
import '../../core/networking/protocol.dart';
import '../../core/services/device_identity.dart';
import '../../core/services/update_checker.dart';
import '../../core/utils/external_url.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_page.dart';
// For [showAppMessage] — hiding its own `EmptyState`/`SectionHeader`, which
// are older duplicates of the ones `design/design.dart` already provides.
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import 'settings_kit.dart';
import 'update_sheet.dart';

/// Version, and the only place in the app that can reach the internet.
class AboutSettingsScreen extends StatelessWidget {
  const AboutSettingsScreen({super.key, this.embedded = false});

  /// True when rendered inside the desktop settings pane.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final page = AppPage(
      title: 'About',
      leading: embedded
          ? null
          : AppIconButton(
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      slivers: [
        SettingsList.sliver(children: const [_AboutSection()]),
      ],
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: context.music.canvas, body: page);
  }
}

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
          subtitle:
              'The only thing here that reaches the internet on its '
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
              // With an update in hand this opens the updater, which downloads
              // and installs it here; with nothing to install it is still just
              // a link to the page. Two behaviours behind one button because
              // they are the same intent — "get the newest Swayve" — and the
              // difference is only whether this app already knows what that is.
              onPressed: () => hasUpdate
                  ? showUpdateSheet(context, release: update)
                  : _open(releasesPage()),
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
