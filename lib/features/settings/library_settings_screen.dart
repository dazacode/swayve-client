import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
import '../../core/widgets/app_page.dart';
import '../../design/design.dart';
import '../../desktop/desktop_controller.dart';
import '../setup/setup_screen.dart';
import 'settings_kit.dart';

/// Where the whole library lives on this computer, and the actions that
/// change it.
///
/// Desktop-only, and always shown inside the settings pane — there is nowhere
/// else in the desktop shell that leads here — so this never wraps itself in
/// a `Scaffold`.
class YourLibrarySettingsScreen extends StatelessWidget {
  const YourLibrarySettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final library = context.watch<LibraryStore>();
    final folder = desktop.musicFolder;

    return AppPage(
      title: 'Your library',
      slivers: [
        SettingsList.sliver(
          children: [
            SettingsSection(
              title: 'Your library',
              rows: [
                SettingsRow(
                  label: 'Kept in',
                  value: folder == null ? 'Not set up yet' : _shortPath(folder),
                  mono: folder != null,
                  valueColor: folder == null
                      ? context.music.textDisabled
                      : null,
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
                        SettingsRow(
                          label: 'Full path',
                          value: folder,
                          mono: true,
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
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
      message:
          'The library index is cleared. Your music files are not touched.',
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
