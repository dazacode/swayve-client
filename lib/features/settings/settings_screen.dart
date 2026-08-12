import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/app_info.dart';
import '../../core/database/app_database.dart';
import '../../core/networking/protocol.dart';
import '../../core/services/app_role.dart';
import '../../core/services/library_store.dart';
import '../../core/services/sound_controller.dart';
import '../../core/services/update_checker.dart';
import '../../core/utils/external_url.dart';
import '../../core/utils/formatting.dart';
import '../../core/widgets/adaptive.dart';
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
              icon: AppIcons.back,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          if (role.isDesktop) const _DesktopSettings() else const _MobileSettings(),
          const SizedBox(height: AppSpacing.lg),
          const _SoundCard(),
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

  Future<void> _confirmForget(
    BuildContext context,
    DesktopController desktop,
  ) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Forget this folder?',
      message: 'The library index is cleared. Your music files are not touched.',
      confirmLabel: 'Forget',
      isDestructive: true,
    );
    if (confirmed) desktop.forgetFolder();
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

/// Way in to the sound settings, showing enough state that the trip is only
/// worth making when something actually needs changing.
class _SoundCard extends StatelessWidget {
  const _SoundCard();

  @override
  Widget build(BuildContext context) {
    final sound = context.watch<SoundController>();

    final summary = switch ((sound.hasEngine, sound.isProcessing)) {
      (false, _) => 'No audio effect on this platform',
      (true, false) => 'Equaliser off · ${sound.route.name}',
      (true, true) => '${sound.matchedPreset?.name ?? 'Custom'} · '
          '${sound.route.name}',
    };

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      onTap: () => AppNavigator.openSound(context),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Sound', style: AppText.titleSm),
                const SizedBox(height: AppSpacing.xxs),
                Text(
                  summary,
                  style: AppText.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const Icon(
            Icons.chevron_right_rounded,
            size: 20,
            color: AppColors.textTertiary,
          ),
        ],
      ),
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

/// Version, and the only place in the app that can reach the internet.
class _AboutCard extends StatefulWidget {
  const _AboutCard();

  @override
  State<_AboutCard> createState() => _AboutCardState();
}

class _AboutCardState extends State<_AboutCard> {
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
          const SizedBox(height: AppSpacing.lg),
          InfoRow(label: 'Version', value: kAppVersion),
          InfoRow(label: 'Sync protocol', value: '$kProtocolVersion'),
          const Divider(height: AppSpacing.xl),
          AdaptiveSwitchRow(
            title: 'Check GitHub for updates',
            subtitle: 'The only thing in this app that uses the internet. Off '
                'by default. It sends nothing about you or your music — just '
                'asks what the newest release is.',
            value: _autoCheck,
            onChanged: (value) {
              setState(
                () => _db.setBoolSetting(SettingKeys.checkForUpdates, value),
              );
              if (value) _check(quiet: true);
            },
          ),
          if (hasUpdate) ...[
            const SizedBox(height: AppSpacing.md),
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: AppColors.accentWash,
                borderRadius: AppRadius.allMd,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${update.name} is available', style: AppText.titleSm),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    'You have $kAppVersion.',
                    style: AppText.caption,
                  ),
                ],
              ),
            ),
          ],
          if (_outcome != null) ...[
            const SizedBox(height: AppSpacing.md),
            Text(_outcome!, style: AppText.caption),
          ],
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              AppButton(
                label: 'Check now',
                icon: Icons.refresh_rounded,
                variant: AppButtonVariant.secondary,
                size: AppButtonSize.small,
                busy: _checking,
                onPressed: _checking ? null : _check,
              ),
              const SizedBox(width: AppSpacing.md),
              AppButton(
                label: hasUpdate ? 'Get it' : 'Releases',
                icon: Icons.open_in_new_rounded,
                variant: hasUpdate
                    ? AppButtonVariant.primary
                    : AppButtonVariant.ghost,
                size: AppButtonSize.small,
                onPressed: () => _open(update?.page ?? releasesPage()),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _open(Uri url) async {
    final opened = await openExternalUrl(url);
    if (opened || !mounted) return;
    showAppMessage(context, 'Open $url in a browser to download it.');
  }
}
