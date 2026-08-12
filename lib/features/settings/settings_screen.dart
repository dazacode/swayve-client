import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/theme/tokens.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/app_button.dart';
import '../../core/widgets/app_input.dart';
import '../../core/widgets/app_page.dart';
import '../../core/widgets/app_surface.dart';
import '../../core/widgets/common.dart';
import '../../desktop/desktop_controller.dart';
import '../../mobile/mobile_controller.dart';

/// Settings for whichever half of the product is running.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, this.embedded = false});

  /// True when rendered inside the desktop shell, which supplies the chrome.
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    final role = context.read<AppRole>();

    final page = AppPage(
      title: 'Settings',
      leading: embedded
          ? null
          : AppIconButton(
              icon: Icons.arrow_back_rounded,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          if (role.isDesktop) const _DesktopSettings() else const _MobileSettings(),
          const SizedBox(height: AppSpacing.lg),
          const _AboutCard(),
        ],
      ),
    );

    if (embedded) return page;
    return Scaffold(backgroundColor: AppColors.canvas, body: page);
  }
}

class _DesktopSettings extends StatelessWidget {
  const _DesktopSettings();

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final library = context.watch<LibraryStore>();

    return Column(
      children: [
        AppCard(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionHeader(
                title: 'Music folder',
                subtitle: 'Everything inside this folder becomes your library',
              ),
              const SizedBox(height: AppSpacing.lg),
              Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: AppColors.surfaceHigh,
                  borderRadius: AppRadius.allMd,
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.folder_rounded,
                        size: 18, color: AppColors.textSecondary),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Text(
                        desktop.musicFolder ?? 'No folder selected',
                        style: AppText.bodySm.copyWith(
                          color: desktop.musicFolder == null
                              ? AppColors.textTertiary
                              : AppColors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                children: [
                  AppButton(
                    label: desktop.hasFolder ? 'Change folder' : 'Choose folder',
                    icon: Icons.folder_open_rounded,
                    onPressed: desktop.chooseFolder,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  if (desktop.hasFolder)
                    AppButton(
                      label: 'Rescan now',
                      icon: Icons.refresh_rounded,
                      variant: AppButtonVariant.secondary,
                      busy: desktop.isScanning,
                      onPressed: desktop.isScanning ? null : desktop.rescan,
                    ),
                  const SizedBox(width: AppSpacing.md),
                  if (desktop.hasFolder)
                    AppButton(
                      label: 'Rebuild library',
                      icon: Icons.build_rounded,
                      variant: AppButtonVariant.ghost,
                      size: AppButtonSize.small,
                      onPressed: desktop.isScanning
                          ? null
                          : () => desktop.rescan(force: true),
                    ),
                  const Spacer(),
                  if (desktop.hasFolder)
                    AppButton(
                      label: 'Forget',
                      variant: AppButtonVariant.danger,
                      size: AppButtonSize.small,
                      onPressed: () => _confirmForget(context, desktop),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              InfoRow(
                label: 'Songs indexed',
                value: pluralize(library.trackCount, 'song'),
              ),
              InfoRow(
                label: 'Formats',
                value: 'MP3, M4A, AAC, FLAC, WAV',
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        _DeviceNameCard(
          name: desktop.identity.name,
          onRename: desktop.rename,
          hint: 'Shown on your phone when pairing',
        ),
        const SizedBox(height: AppSpacing.lg),
        AppCard(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionHeader(title: 'Network'),
              const SizedBox(height: AppSpacing.md),
              InfoRow(
                label: 'Sharing',
                value: desktop.isServerRunning ? 'On' : 'Off',
              ),
              InfoRow(
                label: 'Port',
                value: '${desktop.serverPort ?? '—'}',
              ),
              InfoRow(
                label: 'Addresses',
                value: desktop.addresses.isEmpty
                    ? 'None detected'
                    : desktop.addresses.join(', '),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                children: [
                  AppButton(
                    label: desktop.isServerRunning ? 'Stop sharing' : 'Start sharing',
                    variant: AppButtonVariant.secondary,
                    size: AppButtonSize.small,
                    onPressed: desktop.isServerRunning
                        ? desktop.stopServer
                        : desktop.startServer,
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _confirmForget(BuildContext context, DesktopController desktop) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Forget this folder?'),
        content: const Text(
          'The library index is cleared. Your music files are not touched.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              desktop.forgetFolder();
            },
            child: const Text('Forget',
                style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
  }
}

class _MobileSettings extends StatelessWidget {
  const _MobileSettings();

  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final library = context.watch<LibraryStore>();

    return Column(
      children: [
        AppCard(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionHeader(title: 'Storage'),
              const SizedBox(height: AppSpacing.md),
              InfoRow(
                label: 'Downloaded songs',
                value: pluralize(library.downloadedCount, 'song'),
              ),
              InfoRow(
                label: 'Space used',
                value: formatBytes(library.storageUsedBytes),
              ),
              InfoRow(
                label: 'In library',
                value: pluralize(library.trackCount, 'song'),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        AppCard(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionHeader(title: 'Sync'),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: mobile.autoSync,
                onChanged: mobile.setAutoSync,
                title: const Text('Sync automatically', style: AppText.titleSm),
                subtitle: Text(
                  'Check for new music each time the app opens.',
                  style: AppText.caption,
                ),
              ),
              if (mobile.isPaired)
                InfoRow(label: 'Computer', value: mobile.server!.name),
            ],
          ),
        ),
      ],
    );
  }
}

class _DeviceNameCard extends StatefulWidget {
  const _DeviceNameCard({
    required this.name,
    required this.onRename,
    required this.hint,
  });

  final String name;
  final Future<void> Function(String name) onRename;
  final String hint;

  @override
  State<_DeviceNameCard> createState() => _DeviceNameCardState();
}

class _DeviceNameCardState extends State<_DeviceNameCard> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.name);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(title: 'This computer', subtitle: widget.hint),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppTextField(
                  controller: _controller,
                  hint: 'My PC',
                  onSubmitted: widget.onRename,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              AppButton(
                label: 'Save',
                variant: AppButtonVariant.secondary,
                onPressed: () async {
                  await widget.onRename(_controller.text);
                  if (context.mounted) {
                    showAppMessage(context, 'Name updated.');
                  }
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AboutCard extends StatelessWidget {
  const _AboutCard();

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Music Sync', style: AppText.titleSm),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Your music, on your devices. Nothing leaves your home network — '
            'no accounts, no cloud, no streaming service.',
            style: AppText.bodySm,
          ),
        ],
      ),
    );
  }
}
