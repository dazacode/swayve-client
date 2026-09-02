import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/widgets/app_page.dart';
import '../../core/widgets/common.dart' hide SectionHeader;
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import 'settings_kit.dart';

/// Whether phones can reach this computer, and — under Advanced — where.
///
/// Desktop-only, and always shown inside the settings pane — there is nowhere
/// else in the desktop shell that leads here — so this never wraps itself in
/// a `Scaffold`.
class SharingSettingsScreen extends StatelessWidget {
  const SharingSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return AppPage(
      title: 'Sharing',
      slivers: [
        SettingsList.sliver(
          children: const [_SharingSection(), _WebDavSection()],
        ),
      ],
    );
  }
}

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

/// A general WebDAV surface over the same library, for clients this app has
/// never heard of — Symfonium and the like — that only know how to browse a
/// folder and stream a file. A separate credential pair from phone pairing:
/// see [DesktopController.setWebdavEnabled] for why.
class _WebDavSection extends StatelessWidget {
  const _WebDavSection();

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final enabled = desktop.webdavEnabled;
    final address = desktop.primaryAddress;
    final port = desktop.serverPort;
    final url = address != null && port != null
        ? 'http://$address:$port/dav/'
        : null;
    final password = desktop.webdavPassword;

    return SettingsSection(
      title: 'WebDAV',
      rows: [
        SettingsSwitchRow(
          title: 'Share as a WebDAV folder',
          subtitle:
              'Lets other apps — Symfonium, a NAS client, "connect to '
              'server" on a desktop — browse and stream this library as a '
              'plain folder of music.',
          value: enabled,
          onChanged: desktop.setWebdavEnabled,
        ),
      ],
      footer: !enabled
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingsRow(
                  label: 'Address',
                  value: url ?? 'Waiting for the network…',
                  mono: url != null,
                  chevron: false,
                  onTap: url == null
                      ? null
                      : () => _copy(context, url, 'Address'),
                ),
                SettingsRow(
                  label: 'Username',
                  value: desktop.webdavUsername,
                  mono: true,
                  chevron: false,
                  onTap: () =>
                      _copy(context, desktop.webdavUsername, 'Username'),
                ),
                SettingsRow(
                  label: 'Password',
                  value: password ?? '—',
                  mono: true,
                  chevron: false,
                  onTap: password == null
                      ? null
                      : () => _copy(context, password, 'Password'),
                ),
                const SizedBox(height: AppSpace.md),
                const SettingsNote(
                  'Tap a row to copy it. Plain HTTP on your LAN, same as '
                  'phone sync — nothing leaves the network.',
                ),
                const SizedBox(height: AppSpace.md),
                SettingsActions([
                  SettingsAction(
                    label: 'New password',
                    tone: SettingsActionTone.quiet,
                    onPressed: desktop.regenerateWebdavPassword,
                  ),
                ]),
              ],
            ),
    );
  }

  Future<void> _copy(BuildContext context, String value, String label) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (context.mounted) showAppMessage(context, '$label copied.');
  }
}
