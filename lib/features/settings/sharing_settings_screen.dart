import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/widgets/app_page.dart';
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
      body: const SettingsList(children: [_SharingSection()]),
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
