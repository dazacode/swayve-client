import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../app/router.dart';
import '../../app/theme/tokens.dart';
import '../../core/app_info.dart';
import '../../core/database/app_database.dart';
import '../../core/networking/protocol.dart';
import '../../core/services/app_role.dart';
import '../../core/services/device_identity.dart';
import '../../core/services/library_store.dart';
import '../../core/services/sound_controller.dart';
import '../../core/services/sync_activity.dart';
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
        const SizedBox(height: AppSpacing.lg),
        const _ConversionCard(),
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

/// What the computer can do for a phone that has less room than it does.
///
/// Its job is to answer one question honestly: is there an encoder here or
/// not. When there isn't, the app still works — phones receive files exactly as
/// stored — and this card says so plainly rather than leaving someone to wonder
/// why a quality setting on their phone appears to do nothing.
class _ConversionCard extends StatefulWidget {
  const _ConversionCard();

  @override
  State<_ConversionCard> createState() => _ConversionCardState();
}

class _ConversionCardState extends State<_ConversionCard> {
  int? _cacheBytes;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  Future<void> _measure() async {
    final desktop = context.read<DesktopController>();
    final size = await desktop.transcoder.cacheSizeBytes();
    if (!mounted) return;
    setState(() => _cacheBytes = size);
  }

  @override
  Widget build(BuildContext context) {
    final desktop = context.watch<DesktopController>();
    final transcoder = desktop.transcoder;
    final available = transcoder.isAvailable;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Converting for phones',
            subtitle: 'A phone can ask for smaller copies. This computer makes '
                'them, once, and keeps them for next time.',
          ),
          const SizedBox(height: AppSpacing.md),
          InfoRow(
            label: 'Encoder',
            value: available ? 'Ready' : 'Not available',
          ),
          Text(transcoder.lookup.message, style: AppText.caption),
          if (available) ...[
            const SizedBox(height: AppSpacing.sm),
            InfoRow(
              label: 'Converted copies held',
              value: _cacheBytes == null ? '—' : formatBytes(_cacheBytes!),
            ),
            InfoRow(
              label: 'Converting now',
              value: transcoder.isConverting
                  ? pluralize(transcoder.activeConversions, 'song')
                  : 'Nothing',
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                AppButton(
                  label: 'Clear converted copies',
                  icon: Icons.delete_sweep_rounded,
                  variant: AppButtonVariant.ghost,
                  size: AppButtonSize.small,
                  busy: _clearing,
                  onPressed: _clearing ? null : _clear,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'They rebuild themselves the next time a phone asks, so this '
              'costs time and nothing else.',
              style: AppText.caption,
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _clear() async {
    setState(() => _clearing = true);
    final freed = await context.read<DesktopController>().clearTranscodeCache();
    if (!mounted) return;
    setState(() {
      _clearing = false;
      _cacheBytes = 0;
    });
    showAppMessage(context, '${formatBytes(freed)} freed.');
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
        _DeviceNameCard(
          name: mobile.identity.name,
          onRename: mobile.rename,
          title: 'This phone',
          hint: 'What your computer lists this device as',
        ),
        const SizedBox(height: AppSpacing.lg),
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
              if (mobile.storage.budget case final budget?) ...[
                InfoRow(label: 'Limit', value: formatBytes(budget)),
                const SizedBox(height: AppSpacing.sm),
                AppProgressBar(
                  value: mobile.storage.fractionUsed,
                  height: 6,
                  color: mobile.storage.isOverBudget
                      ? AppColors.danger
                      : AppColors.accent,
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              InfoRow(
                label: 'In library',
                value: pluralize(library.trackCount, 'song'),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        _DownloadsCard(),
        const SizedBox(height: AppSpacing.lg),
        AppCard(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SectionHeader(title: 'Sync'),
              const SizedBox(height: AppSpacing.md),
              AdaptiveSwitchRow(
                title: 'Sync automatically',
                subtitle: 'Check for new music each time the app opens.',
                value: mobile.autoSync,
                onChanged: mobile.setAutoSync,
              ),
              const SizedBox(height: AppSpacing.md),
              if (mobile.isPaired) ...[
                InfoRow(label: 'Computer', value: mobile.server!.name),
                if (mobile.lastSyncAt != null)
                  InfoRow(
                    label: 'Last sync',
                    value: formatRelativeTime(mobile.lastSyncAt!),
                  ),
                const SizedBox(height: AppSpacing.md),
                AppButton(
                  label: 'Open sync',
                  icon: Icons.sync_rounded,
                  variant: AppButtonVariant.secondary,
                  size: AppButtonSize.small,
                  onPressed: () => AppNavigator.openSync(context),
                ),
              ] else ...[
                Text(
                  'No computer connected. Everything already downloaded still '
                  'plays; a computer is only needed to receive new songs.',
                  style: AppText.bodySm,
                ),
                const SizedBox(height: AppSpacing.md),
                AppButton(
                  label: 'Connect a computer',
                  icon: Icons.wifi_tethering_rounded,
                  variant: AppButtonVariant.secondary,
                  size: AppButtonSize.small,
                  onPressed: () => AppNavigator.openSync(context),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        const _LockScreenCard(),
        const SizedBox(height: AppSpacing.lg),
        _MobileRemoveCard(mobile: mobile),
      ],
    );
  }
}

/// Whether a sync will show itself on the Lock Screen, and why not when it
/// won't.
///
/// Every way this feature fails is silent: the sync runs perfectly and the Lock
/// Screen simply stays empty. That is indistinguishable from a bug unless the
/// app says which of the three things happened — and one of them is a switch in
/// Settings that takes two taps to put right, so leaving somebody to guess
/// would be a poor trade for a card this small.
class _LockScreenCard extends StatefulWidget {
  const _LockScreenCard();

  @override
  State<_LockScreenCard> createState() => _LockScreenCardState();
}

class _LockScreenCardState extends State<_LockScreenCard> {
  final _activity = SyncActivity();
  LiveActivityReport? _report;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final report = await _activity.support();
    if (mounted) setState(() => _report = report);
  }

  Future<void> _showSample(BuildContext context) async {
    final shown = await _activity.showSample();
    if (!context.mounted) return;
    showAppMessage(
      context,
      shown
          ? 'Showing a sample for 30 seconds. Lock the phone, or swipe up, and '
              'look at the Lock Screen or the Dynamic Island.'
          : 'iPhone would not show it. The reason is above.',
      isError: !shown,
    );
    // Whether it appeared is the most direct answer this screen has, so the
    // state above is re-read rather than left saying something the attempt has
    // just contradicted.
    await _check();
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    // Nothing is claimed until the platform has answered, and platforms where
    // the idea does not exist say nothing at all rather than explaining an
    // absence nobody noticed.
    if (report == null ||
        report.support == LiveActivitySupport.notThisPlatform) {
      return const SizedBox.shrink();
    }
    final support = report.support;

    final (tint, glyph, title) = switch (support) {
      LiveActivitySupport.ready =>
        (AppColors.success, Icons.check_circle_outline_rounded, 'On'),
      LiveActivitySupport.turnedOff =>
        (AppColors.warning, Icons.toggle_off_outlined, 'Turned off'),
      LiveActivitySupport.renamedApart => (
          AppColors.warning,
          Icons.link_off_rounded,
          'Installed under another name'
        ),
      LiveActivitySupport.missingExtension =>
        (AppColors.textTertiary, Icons.extension_off_outlined, 'Not installed'),
      LiveActivitySupport.systemTooOld => (
          AppColors.textTertiary,
          Icons.phonelink_off_rounded,
          'Not on this iPhone'
        ),
      LiveActivitySupport.notThisPlatform =>
        (AppColors.textTertiary, Icons.close_rounded, ''),
    };

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(
            title: 'Lock Screen progress',
            subtitle: Platform.isAndroid
                ? 'A sync in progress, in the notification shade and on the '
                    'Lock Screen.'
                : 'A sync in progress, on the Lock Screen and in the '
                    'Dynamic Island.',
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Icon(glyph, size: 18, color: tint),
              const SizedBox(width: AppSpacing.md),
              Expanded(child: Text(title, style: AppText.titleSm)),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            switch (support) {
              // The two platforms are not describing the same behaviour here,
              // and saying so is the point. iOS suspends a backgrounded app
              // within seconds, so the sync stops and the card admits it;
              // Android runs a foreground service and the count really does
              // keep climbing. A shared sentence would have to be false for
              // one of them.
              LiveActivitySupport.ready => Platform.isAndroid
                  ? 'The next sync will show its progress without the app '
                      'being open, and will keep downloading while it does.'
                  : 'The next sync will show its progress without the app '
                      'being open. Downloads still stop when iPhone suspends '
                      'the app, and the card says so when they do.',
              LiveActivitySupport.turnedOff => Platform.isAndroid
                  ? 'Notifications are switched off for this app, so there is '
                      'nowhere to show it. Syncing itself is unaffected.'
                  : 'Live Activities are switched off for this app. Settings → '
                      'Music Sync → Live Activities turns them back on.',
              LiveActivitySupport.missingExtension =>
                'This copy of the app was installed without the part that '
                    'draws it. Sideloading tools offer to strip app '
                    'extensions — with a free Apple ID each one uses up an App '
                    'ID, so the option exists for a reason and is easy to '
                    'leave on. Reinstall with extensions kept to get it back.',
              LiveActivitySupport.renamedApart =>
                'The part that draws it was installed under a name that no '
                    'longer sits beneath this app, so iPhone will not run it — '
                    'which is what an empty black card in the Dynamic Island '
                    'means. Sideloading tools give an app a unique name when '
                    'signing with a free Apple ID; this one renamed the app '
                    'without renaming its extension to match. Delete the app, '
                    'clear the tool\'s cache, and install again without '
                    'changing the bundle identifier.',
              LiveActivitySupport.systemTooOld =>
                'Live Activities need iOS 16.2 or newer. Everything else in '
                    'the app works exactly as it does elsewhere.',
              LiveActivitySupport.notThisPlatform => '',
            },
            style: AppText.bodySm,
          ),
          // The evidence, when there is a disagreement to see. Two identifiers
          // side by side settle in one glance an argument that otherwise takes
          // a rebuild and a reinstall to have.
          if (support == LiveActivitySupport.renamedApart) ...[
            const SizedBox(height: AppSpacing.md),
            InfoRow(label: 'App', value: report.appId),
            InfoRow(label: 'Extension', value: report.extensionId),
          ],
          if (support == LiveActivitySupport.turnedOff) ...[
            const SizedBox(height: AppSpacing.lg),
            AppButton(
              label: 'Open Settings',
              icon: Icons.open_in_new_rounded,
              variant: AppButtonVariant.secondary,
              size: AppButtonSize.small,
              onPressed: () async {
                await SyncActivity().openSettings();
                // Coming back is the moment the answer may have changed, and
                // a card still saying "turned off" after someone has just
                // turned it on would be the last thing they read.
                await _check();
              },
            ),
          ],
          if (support.isReady) ...[
            const SizedBox(height: AppSpacing.lg),
            Text(
              Platform.isAndroid
                  ? 'It sits quietly in the shade rather than buzzing: the '
                      'channel is set to silent, so a sync that takes an hour '
                      'never interrupts anything.'
                  : 'On iPhone 14 Pro and later this appears in the Dynamic '
                      'Island as well. Every other iPhone shows it on the Lock '
                      'Screen and in Notification Centre, and never at the top '
                      'of the screen while you are using something else.',
              style: AppText.caption,
            ),
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Show a test card',
              icon: Icons.play_circle_outline_rounded,
              variant: AppButtonVariant.secondary,
              size: AppButtonSize.small,
              onPressed: () => _showSample(context),
            ),
          ],
        ],
      ),
    );
  }
}

/// The two things on a phone that throw something away.
///
/// In their own card at the bottom, away from the switches. Both are
/// recoverable in the way that matters — the music is still on the computer —
/// and both say so, because a red button over someone's music library should
/// never leave them guessing how much it takes.
class _MobileRemoveCard extends StatelessWidget {
  const _MobileRemoveCard({required this.mobile});

  final MobileController mobile;

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryStore>();
    final downloaded = library.downloadedCount;

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(title: 'Remove'),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Nothing here touches your computer. Anything removed can be '
            'downloaded again.',
            style: AppText.caption,
          ),
          const SizedBox(height: AppSpacing.lg),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.sm,
            children: [
              AppButton(
                label: 'Remove all downloads',
                icon: Icons.delete_sweep_rounded,
                variant: AppButtonVariant.danger,
                size: AppButtonSize.small,
                onPressed:
                    downloaded == 0 ? null : () => _confirmRemoveAll(context),
              ),
              if (mobile.isPaired)
                AppButton(
                  label: 'Disconnect computer',
                  icon: Icons.link_off_rounded,
                  variant: AppButtonVariant.ghost,
                  size: AppButtonSize.small,
                  onPressed: () => _confirmUnpair(context),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _confirmRemoveAll(BuildContext context) async {
    final library = context.read<LibraryStore>();
    final count = library.downloadedCount;
    final size = formatBytes(library.storageUsedBytes);

    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Remove ${pluralize(count, 'song')}?',
      message: 'Frees $size on this phone. The songs stay in your library and '
          'on your computer, so you can download them again whenever you want.',
      confirmLabel: 'Remove',
      isDestructive: true,
    );
    if (!confirmed || !context.mounted) return;

    final freed = await mobile.removeAllDownloads();
    if (!context.mounted) return;
    showAppMessage(context, '${formatBytes(freed)} freed.');
  }

  Future<void> _confirmUnpair(BuildContext context) async {
    final confirmed = await showAdaptiveConfirm(
      context,
      title: 'Disconnect computer?',
      message: 'Your downloaded music stays on this phone and keeps playing. '
          "You'll need to pair again to sync new songs.",
      confirmLabel: 'Disconnect',
      isDestructive: true,
    );
    if (confirmed) await mobile.unpair();
  }
}

/// Way in to the download settings, summarising the two numbers that decide
/// how much of a library fits on the phone.
class _DownloadsCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final mobile = context.watch<MobileController>();
    final budget = mobile.storage.budget;

    final summary = [
      mobile.downloadProfile.label,
      budget == null ? 'no storage limit' : '${formatBytes(budget)} limit',
      if (mobile.atOtherQuality.isNotEmpty)
        '${mobile.atOtherQuality.length} at another quality',
    ].join(' · ');

    return AppCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      onTap: () => AppNavigator.openDownloads(context),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Downloads', style: AppText.titleSm),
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
    this.title = 'This computer',
  });

  final String name;
  final Future<void> Function(String name) onRename;
  final String hint;
  final String title;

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
          SectionHeader(title: widget.title, subtitle: widget.hint),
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
          // Worth showing because the two kinds of id behave differently when
          // the app is reinstalled: one the system assigns comes back the
          // same and rejoins the pairing the computer already has, one this
          // app generated does not and arrives as a new device.
          if (DeviceIdentity.isSystemAssigned)
            const InfoRow(
              label: 'Device ID',
              // Short enough to fit the row. "Assigned by Android" is the part
              // that matters: it is what makes reinstalling the app rejoin the
              // pairing rather than arrive as a second phone.
              value: 'Assigned by Android',
            ),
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
    // No context on purpose: this is the releases page, which ends in a
    // download. See _openReleases in mobile_sync_screen.dart.
    final opened = await openExternalUrl(url);
    if (opened || !mounted) return;
    showAppMessage(context, 'Open $url in a browser to download it.');
  }
}
